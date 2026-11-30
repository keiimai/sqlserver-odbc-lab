# --- SQL Server に ODBC で接続し、データと SQL Server の版を取得する（対：R/odbc.R、../README.md「確認」）---
from __future__ import annotations

import os
import re
from collections.abc import Callable, Iterator, Sequence
from contextlib import closing, contextmanager
from pathlib import Path
from typing import Any

import yaml

# --- pyodbc を読む（入っていないか unixODBC が無ければ None。診断で知らせるため、読み込みでは止めない）（../README.md「使い方」）---
try:
    import pyodbc
except ImportError:
    pyodbc = None


# --- 約束事（../contract）のファイルのパス（無ければプロジェクトの根の隣。LAB_CONTRACT_DIR で変えられる）（../README.md「確認」）---
def contract_path(*parts: str) -> Path:
    directory = os.environ.get("LAB_CONTRACT_DIR")
    base = Path(directory) if directory else Path(__file__).resolve().parents[2] / "contract"
    return base.joinpath(*parts)


# --- 接続の既定（../contract/connection.yaml）（../README.md「使い方」）---
def contract_connection() -> dict[str, Any]:
    return yaml.safe_load(contract_path("connection.yaml").read_text(encoding="utf-8"))


# --- 接続設定を環境変数と既定値から読む（証明書はラボの接続先だけ既定で信頼する）（../README.md「使い方」）---
def odbc_settings() -> dict[str, str]:
    defaults = contract_connection()
    server = os.environ.get(
        "LAB_SQL_SERVER",
        f"tcp:{defaults['host']}," + os.environ.get("LAB_SQL_PORT", str(defaults["port"])),
    )
    local_lab = re.fullmatch(defaults["local_server_pattern"], server) is not None
    return {
        "driver": os.environ.get("LAB_ODBC_DRIVER", defaults["driver"]),
        "server": server,
        "database": os.environ.get("LAB_SQL_DATABASE", defaults["database"]),
        "uid": os.environ.get("LAB_SQL_USER", defaults["user"]),
        "trust_server_certificate": os.environ.get(
            "LAB_TRUST_SERVER_CERTIFICATE", "yes" if local_lab else "no"
        ),
    }


# --- 接続文字列の値を {} で囲む（; や } を含む値も渡せる）（../README.md「使い方」）---
def _odbc_value(value: str) -> str:
    return "{" + value.replace("}", "}}") + "}"


# --- 接続文字列に足す設定（LAB_ODBC_EXTRA の「キー=値;…」。認証方式などを持ち込み先に合わせる）（../README.md「使い方」）---
def odbc_extra(text: str | None = None) -> dict[str, str]:
    text = os.environ.get("LAB_ODBC_EXTRA", "") if text is None else text
    parts = [part.strip() for part in text.split(";") if part.strip()]
    if any(re.match(r"^[^=]+=", part) is None for part in parts):
        raise ValueError("LAB_ODBC_EXTRA は「キー=値;キー=値」の形にしてください。")
    extra = {}
    seen: set[str] = set()
    for part in parts:
        key, value = part.split("=", 1)
        key = key.strip()
        if key.lower() in seen:
            raise ValueError(f"LAB_ODBC_EXTRA に同じキーが 2 回あります（{key}）。")
        seen.add(key.lower())
        extra[key] = value.strip()
    return extra


# --- パスワードを使わない認証か（LAB_ODBC_EXTRA に Trusted_Connection=yes）（../README.md「使い方」）---
def odbc_trusted(extra: dict[str, str] | None = None) -> bool:
    extra = odbc_extra() if extra is None else extra
    values = [value for key, value in extra.items() if key.lower() == "trusted_connection"]
    return bool(values) and values[0].lower() == "yes"


# --- 接続を開く（database を省くと設定のデータベース）（../README.md「使い方」）---
def odbc_connect(database: str | None = None) -> Any:
    extra = odbc_extra()
    trusted = odbc_trusted(extra)
    password = os.environ.get("LAB_SQL_PASSWORD", "")
    if not trusted and not password:
        raise RuntimeError("LAB_SQL_PASSWORD を設定してください。")
    if pyodbc is None:
        raise RuntimeError("pyodbc が入っていません。")
    settings = odbc_settings()
    parts = {
        "DRIVER": settings["driver"],
        "SERVER": settings["server"],
        "DATABASE": settings["database"] if database is None else database,
        **({} if trusted else {"UID": settings["uid"], "PWD": password}),
        "Encrypt": "yes",
        "TrustServerCertificate": settings["trust_server_certificate"],
        **extra,
    }
    text = ";".join(f"{key}={_odbc_value(value)}" for key, value in parts.items())
    return pyodbc.connect(text, timeout=10, autocommit=True)


# --- SQL の結果を読む間だけカーソルを開く（../README.md「確認」）---
@contextmanager
def _executed_cursor(sql: str, database: str | None, params: Sequence[Any] | None) -> Iterator[Any]:
    """SQL を一度実行し、結果の読み取りが終わったら接続を閉じる。"""
    with closing(odbc_connect(database)) as connection:
        cursor = connection.cursor()
        cursor.execute(sql, *(params or ()))
        yield cursor


# --- 取得結果と ODBC ドライバーが返す列の型をそろえる（../README.md「確認」）---
def _query_with_types(sql: str) -> tuple[list[str], list[tuple], dict[str, type]]:
    """型検査で使う列名・行・列の受取型を同じ結果セットから取る。"""
    with _executed_cursor(sql, None, None) as cursor:
        columns = [col[0] for col in cursor.description]
        types = {col[0]: col[1] for col in cursor.description}
        return columns, [tuple(row) for row in cursor], types


# --- 1 つの SELECT を流して、列名と行を返す（接続は毎回閉じる）（../README.md「使い方」）---
def odbc_each_chunk(
    sql: str,
    handler: Callable,
    params: Sequence[Any] | None = None,
    batch_size: int | float = 1000,
    database: str | None = None,
) -> dict[str, Any]:
    if not callable(handler):
        raise ValueError("handler は関数にしてください。")
    if (
        isinstance(batch_size, bool)
        or not isinstance(batch_size, (int, float))
        or not 1 <= batch_size <= 2147483647
        or (isinstance(batch_size, float) and not batch_size.is_integer())
    ):
        raise ValueError("batch_size は正の整数にしてください。")
    if params is not None and not isinstance(params, (list, tuple)):
        raise ValueError("params はリストにしてください。")
    size = int(batch_size)
    with _executed_cursor(sql, database, params) as cursor:
        if not cursor.description:
            raise ValueError("SQL は結果セットを返しません。")
        columns = [column[0] for column in cursor.description]
        count = 0
        while True:
            rows = [tuple(row) for row in cursor.fetchmany(size)]
            if not rows:
                break
            handler(columns, rows)
            count += len(rows)
    return {"n_rows": count, "columns": columns}


# --- 1 つの SELECT を流し、分けて読んだ行をまとめて列名と行で返す（接続は毎回閉じる）（../README.md「確認」）---
def odbc_query(
    sql: str,
    database: str | None = None,
    params: Sequence[Any] | None = None,
    batch_size: int | float = 1000,
) -> tuple[list[str], list[tuple[Any, ...]]]:
    rows: list[tuple[Any, ...]] = []
    metadata = odbc_each_chunk(
        sql,
        lambda columns, chunk: rows.extend(chunk),
        params=params,
        batch_size=batch_size,
        database=database,
    )
    columns = metadata["columns"]
    return columns, rows


# --- SQL Server の版と種類（秘密ではない。取れなければ空）（README.md「確認」）---
def odbc_server_version() -> dict[str, str]:
    sql = (
        "SELECT CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(128)) AS version, "
        "CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS edition"
    )
    try:
        columns, rows = odbc_query(sql, database="master")
    except Exception:  # noqa: BLE001 - 版が取れなくても確認は止めない
        columns, rows = [], []
    ok = columns == ["version", "edition"] and len(rows) == 1 and None not in rows[0]
    return {
        "sql_server_version": str(rows[0][0]) if ok else "",
        "sql_server_edition": str(rows[0][1]) if ok else "",
    }
