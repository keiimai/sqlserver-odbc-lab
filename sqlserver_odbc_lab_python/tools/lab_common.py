# --- ラボの各操作に共通する確認・Docker の操作・結果の記録（対：tools/lab-common.R、README.md「使い方」）---
from __future__ import annotations

import hashlib
import os
import re
import subprocess
import sys
from collections.abc import Callable, Sequence
from datetime import datetime
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

#: SQL Server と解析環境をつなぐネットワークの名前。
LAB_NETWORK = "sqlserver-odbc-lab"

#: この言語の名前（../images/ の tar から、この言語のイメージを選ぶ）。
LAB_LANGUAGE = "python"


# --- プロジェクトの根で実行しているか確かめる（README.md「使い方」）---
def lab_root_check() -> None:
    if not (Path("compose.yaml").is_file() and Path("tools/lab.py").is_file()):
        raise RuntimeError("このプロジェクトの根を作業フォルダにしてください。")
    lab_runner_check()


# --- 検査・実行のコンテナで実行しているか確かめる（README.md「使い方」）---
def lab_runner_check() -> None:
    if os.environ.get("LAB_RUNNER") != "1":
        raise RuntimeError(
            "検査・実行のコンテナの中で走らせてください（ラボの根で ./lab python <操作>）。"
        )


# --- 対象の設定で Docker Compose を呼ぶ（README.md「使い方」）---
def lab_compose(
    args: Sequence[str], *, db: bool = False, extra_file: str | None = None, capture: bool = False
) -> str | None:
    lab_root_check()
    files = ["-f", "compose.yaml"]
    if os.environ.get("LAB_KRB5_CONF_MOUNT"):
        files += ["-f", "compose.kerberos.yaml"]
    if os.environ.get("LAB_QUARTO_MOUNT"):
        files += ["-f", "compose.quarto.yaml"]
    if db:
        storage = os.environ.get("LAB_SQL_STORAGE", "ephemeral")
        if storage not in ("ephemeral", "persistent"):
            raise ValueError("LAB_SQL_STORAGE は ephemeral または persistent にしてください。")
        directory = Path(os.environ.get("LAB_SQLSERVER_DIR", Path("..") / "sqlserver"))
        files = ["-f", str(directory / "compose.yaml")]
        if storage == "persistent":
            files += ["-f", str(directory / "compose.persistent.yaml")]
    if extra_file is not None:
        files += ["-f", extra_file]
    options = {"capture_output": True, "text": True} if capture else {}
    result = subprocess.run(["docker", "compose", *files, *args], check=False, **options)
    if result.returncode != 0:
        raise RuntimeError(f"docker compose が失敗しました（exit {result.returncode}）。")
    return result.stdout if capture else None


# --- 知らせを標準エラーに書く（README.md「使い方」）---
def lab_message(text: str) -> None:
    print(text, file=sys.stderr, flush=True)


# --- SQL Server とドライバーの使用条件への同意を確かめる（README.md「確認」）---
def lab_eula_check() -> None:
    if os.environ.get("LAB_ACCEPT_EULA") != "Y":
        raise RuntimeError(
            "SQL Server と Microsoft ODBC Driver の使用条件に同意してから、"
            "LAB_ACCEPT_EULA=Y を設定してください。"
        )


# --- 既にある SQL Server を使うか確かめる（README.md「確認」）---
def lab_existing_server() -> bool:
    return bool(os.environ.get("LAB_SQL_SERVER"))


# --- 接続文字列に足す設定を読み、重複するキーを確かめる（../README.md「使い方」）---
def lab_extra() -> dict[str, str]:
    text = os.environ.get("LAB_ODBC_EXTRA", "")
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


# --- パスワードを使わない認証か確かめる（../README.md「使い方」）---
def lab_trusted() -> bool:
    return any(
        key.lower() == "trusted_connection" and value.lower() == "yes"
        for key, value in lab_extra().items()
    )


# --- 事前検査の結果の行を作る（README.md「確認」）---
def lab_row(stage: str, item: str, status: str, detail: str = "") -> tuple[str, str, str, str]:
    return (stage, item, status, detail)


# --- 実行環境の決まりから記録の時刻帯を読む（../README.md「確認」）---
def lab_timezone() -> str:
    path = Path(os.environ.get("LAB_CONTRACT_DIR", Path("..") / "contract")) / "runtime.yaml"
    lines = path.read_text(encoding="utf-8").splitlines() if path.is_file() else []
    found = [line for line in lines if line.startswith("timezone:")]
    return re.sub(r'^timezone:\s*"?|"?\s*$', "", found[0]) if len(found) == 1 else "Asia/Tokyo"


# --- CSV 用の文字列を二重引用符で囲む（../README.md「結果の確認」）---
def lab_csv_quote(text: str) -> str:
    return '"' + str(text).replace('"', '""') + '"'


# --- 文字の表を共通の書式で CSV に書く（../README.md「結果の確認」）---
def lab_write_csv(columns: Sequence[str], rows: Sequence[Sequence[str]], path: Path) -> Path:
    lines = [",".join(lab_csv_quote(name) for name in columns)]
    lines += [",".join(lab_csv_quote(value) for value in row) for row in rows]
    with path.open("w", encoding="utf-8-sig", newline="") as sink:
        sink.write("\n".join(lines) + "\n")
    return path


# --- 成否と結果ファイルを一覧に追記する（README.md「確認」）---
def lab_append_result(
    kind: str,
    statuses: Sequence[str],
    items: Sequence[str],
    file: str | Path,
    run_id: str | None = None,
) -> Path:
    path = Path(os.environ.get("LAB_RESULTS_FILE", Path("outputs") / "tables" / "lab-results.csv"))
    path.parent.mkdir(parents=True, exist_ok=True)
    result = "FAIL" if "FAIL" in statuses else "WARN" if "WARN" in statuses else "PASS"
    failed = "・".join(i for i, s in zip(items, statuses, strict=True) if s not in ("PASS", "SKIP"))
    values = [
        datetime.now(ZoneInfo(lab_timezone())).strftime("%Y-%m-%d %H:%M:%S"),
        kind,
        result,
        failed,
        os.environ.get("LAB_RUN_ID", "") if run_id is None else run_id,
        str(file),
    ]

    new = not path.is_file()
    with path.open("a", encoding="utf-8-sig" if new else "utf-8", newline="") as sink:
        if new:
            header = ["time", "kind", "result", "failed", "run_id", "file"]
            sink.write(",".join(lab_csv_quote(name) for name in header) + "\n")
        sink.write(",".join(lab_csv_quote(value) for value in values) + "\n")
    return path


# --- 操作の記録に、いま実行している段を残す（README.md「結果の確認」）---
def lab_operation_stage(stage: str) -> None:
    directory = os.environ.get("LAB_OPERATION_DIR")
    if directory:
        (Path(directory) / "stage.txt").write_text(stage + "\n", encoding="utf-8")


# --- 段を順に実行し、成否と停止した段を記録する（README.md「確認」）---
def lab_run_stages(kind: str, stages: Sequence[tuple[str, Callable[[], Any]]]) -> None:
    stage = stages[0][0]
    try:
        for stage, run in stages:  # noqa: B007
            lab_operation_stage(stage)
            run()
    except Exception:
        lab_append_result(kind, ["FAIL"], [stage], os.environ.get("LAB_PREFLIGHT_FILE", ""))
        raise
    lab_append_result(kind, ["PASS"], [stage], os.environ.get("LAB_PREFLIGHT_FILE", ""))


# --- ファイルの SHA-256 を求める（README.md「確認」）---
def lab_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()
