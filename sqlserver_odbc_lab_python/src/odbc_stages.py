# --- 通しの確認とノートブックで使う、段ごとの取り出しと判定（対：R/odbc-stages.R、../README.md「確認」）---
from __future__ import annotations

import contextlib
import io
import json
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import Any

from fixture import (
    fixture_chunk_add,
    fixture_chunk_start,
    fixture_chunk_table,
    fixture_expected,
    fixture_require_summary_columns,
    fixture_summary,
)
from odbc import _query_with_types, odbc_each_chunk, odbc_query, odbc_server_version
from odbc_checks import ODBC_TYPES_SQL, odbc_check, odbc_type_checks
from odbc_schema import ODBC_SCHEMA_COLUMNS, odbc_describe
from odbc_validation import odbc_validate, odbc_validation_failed, odbc_validation_table


# --- SELECT 1 で接続を確かめ、SQL Server の版と種類を読む（README.md「確認」）---
def odbc_stage_connection(on_connected: Callable[[str], None] | None = None) -> dict[str, Any]:
    with contextlib.redirect_stdout(io.StringIO()):
        odbc_check(write=False)
    status = "PASS"
    if on_connected is not None:
        on_connected(status)
    return {"status": status, "detail": "", "value": odbc_server_version()}


# --- 型の見本を取り出し、通らなかった項目の名前をまとめる（README.md「確認」）---
def odbc_stage_types() -> dict[str, Any]:
    table = odbc_type_checks(*_query_with_types(ODBC_TYPES_SQL))
    failed = [row[0] for row in table if row[1] != "PASS"]
    return {"status": "FAIL" if failed else "PASS", "detail": ",".join(failed), "value": table}


# --- 結果の列の型を調べ、列数を補足にする（README.md「確認」）---
def odbc_stage_describe(
    sql: str, params: Sequence[Any], metadata_sql: str, metadata_params: str
) -> dict[str, Any]:
    schema = odbc_describe(
        sql, params=params, metadata_sql=metadata_sql, metadata_params=metadata_params
    )
    rows = [tuple(entry[name] for name in ODBC_SCHEMA_COLUMNS) for entry in schema]
    return {"status": "PASS", "detail": f"columns={len(rows)}", "value": rows}


# --- 条件付きの SQL で全行を取り出し、行数を補足にする（README.md「確認」）---
def odbc_stage_extract(sql: str, params: Sequence[Any], batch_size: int) -> dict[str, Any]:
    columns, rows = odbc_query(sql, params=params, batch_size=batch_size)
    return {"status": "PASS", "detail": f"rows={len(rows)}", "value": (columns, rows)}


# --- 取り出した表を検証し、通らなかった検査の名前をまとめる（README.md「確認」）---
def odbc_stage_validation(
    columns: list[str], rows: list[tuple], path: str | Path
) -> dict[str, Any]:
    spec = json.loads(Path(path).read_text(encoding="utf-8"))
    validation = odbc_validate(columns, rows, spec, write=False)
    return {
        "status": "PASS" if validation["ok"] else "FAIL",
        "detail": odbc_validation_failed(validation),
        "value": {"validation": validation, "table": odbc_validation_table(validation)},
    }


# --- 集計して期待値と比べる（集計できた時点で呼ぶ側に表を渡せる）（README.md「確認」）---
def odbc_stage_summary(
    columns: list[str],
    rows: list[tuple],
    on_totals: Callable[[list[tuple[str, int, int]]], Any] | None = None,
) -> dict[str, Any]:
    fixture_require_summary_columns(columns)
    if columns.count("category") > 1 or columns.count("score") > 1:
        raise ValueError("取得結果の列名が不正です。")
    totals = fixture_summary(dict(zip(columns, row, strict=True)) for row in rows)
    if on_totals is not None:
        on_totals(totals)
    same = totals == fixture_expected()
    return {
        "status": "PASS" if same else "FAIL",
        "detail": "" if same else "期待値と違う",
        "value": totals,
    }


# --- 少しずつ読みながら集計し、まとめて読んだときの行数と比べる（README.md「確認」）---
def odbc_stage_chunk(
    sql: str, params: Sequence[Any], batch_size: int, n_rows: int
) -> dict[str, Any]:
    running = fixture_chunk_start()

    # --- 受け取った分だけ集計済みの値に加える（../README.md「確認」）---
    def add(columns: list[str], rows: list[tuple]) -> None:
        nonlocal running
        running = fixture_chunk_add(running, columns, rows)

    odbc_each_chunk(sql, add, params=params, batch_size=batch_size)
    table = fixture_chunk_table(running)
    same = not isinstance(n_rows, bool) and running["n_rows"] == n_rows
    detail = f"rows={running['n_rows']}" if same else "行数がまとめて読んだときと違う"
    return {
        "status": "PASS" if same else "FAIL",
        "detail": detail,
        "value": {"running": running, "table": table},
    }
