# --- 切り出し用 SQL を実行前に検査する（呼び出し元：check-user-sql.sh、../README.md「利用者が作った SQL を検査する」）---
import re
import sys
from pathlib import Path

#: コメントと引用を区別し、文字列や識別子の中の語を命令として数えない。
TOKEN = re.compile(
    r"(?P<space>\s+)|(?P<line>--[^\r\n]*)|(?P<block>/\*)"
    r"""|(?P<quoted>'(?:''|[^'])*'|"(?:""|[^"])*"|\[(?:\]\]|[^\]])*\])"""
    r"|(?P<word>[\w@$#]+)|(?P<symbol>.)"
)
#: T-SQL のブロックコメントは入れ子にできる。
COMMENT_EDGE = re.compile(r"/\*|\*/")
#: sqlcmd が行頭で解釈する、バッチ区切り以外のコマンド。
SQLCMD_COMMAND = re.compile(r"^[^\S\r\n]*(?::|!!|(?:ED|EXIT|LIST|QUIT|RESET)\b)", re.I | re.M)
#: Quarto で使えない、行頭の GO によるバッチ区切り。
GO_LINE = re.compile(r"^[^\S\r\n]*(GO)(?=[^\S\r\n]*(?:$|--|/\*|[0-9]))", re.I | re.M)
#: SELECT に含めない文や、単独でデータや状態を変える操作。
NON_QUERY = frozenset(
    [
        "ALTER",
        "BACKUP",
        "BEGIN",
        "BREAK",
        "BULK",
        "CHECKPOINT",
        "CLOSE",
        "COMMIT",
        "CONVERSATION",
        "CREATE",
        "DBCC",
        "DEALLOCATE",
        "DECLARE",
        "DELETE",
        "DENY",
        "DISABLE",
        "DROP",
        "ENABLE",
        "EXEC",
        "EXECUTE",
        "GOTO",
        "GRANT",
        "IF",
        "INSERT",
        "INTO",
        "KILL",
        "MERGE",
        "OPEN",
        "OPENQUERY",
        "OPENROWSET",
        "OPENDATASOURCE",
        "PRINT",
        "RAISERROR",
        "RECEIVE",
        "RECONFIGURE",
        "RESTORE",
        "RETURN",
        "REVERT",
        "REVOKE",
        "ROLLBACK",
        "SAVE",
        "SEND",
        "SET",
        "SHUTDOWN",
        "THROW",
        "TRUNCATE",
        "UPDATE",
        "UPDATETEXT",
        "USE",
        "WAITFOR",
        "WHILE",
        "WRITETEXT",
    ]
)
#: 実行前に拒否したファイルごとに記録する説明。
SELECT_ERROR = "切り出し用 SQL は、GO を含めず、結果を返す SELECT 1文にしてください。"
SQLCMD_ERROR = "切り出し用 SQL では、GO 以外の sqlcmd コマンドは使えません。"
INTO_ERROR = "切り出し用 SQL では、テーブルを作る SELECT INTO は使えません。"
TEXT_ERROR = "SQL を読み取れません。UTF-8 と引用符・コメントの閉じ方を確認してください。"


# --- 入れ子のブロックコメントを読み飛ばす（../README.md「利用者が作った SQL を検査する」）---
def comment_end(sql: str, start: int) -> int:
    depth = 1
    for match in COMMENT_EDGE.finditer(sql, start):
        depth += 1 if match[0] == "/*" else -1
        if depth == 0:
            return match.end()
    raise ValueError(TEXT_ERROR)


# --- 引用をひとまとまりにして、SQL を語と記号に分ける（../README.md「利用者が作った SQL を検査する」）---
def sql_tokens(sql: str) -> list[tuple[str, int]]:
    tokens = []
    pos = 0
    while pos < len(sql):
        match = TOKEN.match(sql, pos)
        kind = match.lastgroup
        start = pos
        pos = match.end()
        if kind == "block":
            pos = comment_end(sql, pos)
        elif kind == "quoted":
            tokens.append(("<quoted>", start))
        elif kind == "word":
            tokens.append((match[0].upper(), start))
        elif kind == "symbol":
            if match[0] in {"'", '"', "["}:
                raise ValueError(TEXT_ERROR)
            tokens.append((match[0], start))
    return tokens


# --- Quarto の切り出し用 SQL が、結果を返す SELECT 1文か確かめる（../README.md「Quarto で一括検査する」）---
def check_select(sql: str, positioned: list[tuple[str, int]]) -> None:
    go = {match.start(1) for match in GO_LINE.finditer(sql)}
    if any(token == "GO" and pos in go for token, pos in positioned):
        raise ValueError(SELECT_ERROR)
    tokens = [token for token, _ in positioned]
    first = next((index for index, token in enumerate(tokens) if token != ";"), len(tokens))
    while tokens and tokens[-1] == ";":
        tokens.pop()
    tokens = tokens[first:]
    if not tokens or tokens[0] not in {"SELECT", "WITH"}:
        raise ValueError(SELECT_ERROR)
    if ";" in tokens or NON_QUERY.intersection(tokens):
        raise ValueError(SELECT_ERROR)
    if any(tokens[index : index + 3] == ["NEXT", "VALUE", "FOR"] for index in range(len(tokens))):
        raise ValueError(SELECT_ERROR)

    depth = 0
    found = False
    for index, token in enumerate(tokens):
        if token == "(":
            depth += 1
        elif token == ")":
            depth -= 1
            if depth < 0:
                raise ValueError(SELECT_ERROR)
        elif depth == 0 and token == "SELECT":
            prior = index - (2 if index and tokens[index - 1] == "ALL" else 1)
            if found and (prior < 0 or tokens[prior] not in {"UNION", "INTERSECT", "EXCEPT"}):
                raise ValueError(SELECT_ERROR)
            found = True
        elif (
            depth == 0
            and token.startswith("@")
            and not token.startswith("@@")
            and tokens[index + 1 : index + 2] == ["="]
        ):
            raise ValueError(SELECT_ERROR)
    if not found or depth:
        raise ValueError(SELECT_ERROR)


# --- 実行前に拒否したファイルと理由を記録する（../README.md「利用者が作った SQL を検査する」）---
def record_rejected(mode: str, run_dir: Path) -> None:
    rejected = run_dir / "rejected"
    rejected.mkdir()
    for path in (run_dir / "extract").iterdir():
        try:
            sql = path.read_text(encoding="utf-8-sig")
            tokens = sql_tokens(sql)
            if mode == "sqlcmd":
                if SQLCMD_COMMAND.search(sql):
                    raise ValueError(SQLCMD_ERROR)
                if any(token == "INTO" for token, _ in tokens):
                    raise ValueError(INTO_ERROR)
            else:
                check_select(sql, tokens)
        except UnicodeError:
            (rejected / path.name).write_text(TEXT_ERROR + "\n", encoding="utf-8")
        except ValueError as exc:
            (rejected / path.name).write_text(str(exc) + "\n", encoding="utf-8")


if __name__ == "__main__":
    record_rejected(sys.argv[1], Path(sys.argv[2]))
