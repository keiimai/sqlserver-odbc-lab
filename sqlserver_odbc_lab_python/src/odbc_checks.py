# --- SQL Server への接続・権限・型を検査する（対：R/odbc-checks.R、../README.md「使い方」）---
from __future__ import annotations

import contextlib
import io
import os
import re
import socket
from collections.abc import Callable
from datetime import date, datetime
from decimal import Decimal
from typing import Any

import odbc
from odbc import _query_with_types, odbc_query, odbc_settings, odbc_trusted
from odbc_output import odbc_check_row, odbc_write_check


# --- 検査を走らせ、write=True なら成否によらず結果を CSV に書いてから、失敗なら止める（繋がらなければ query の FAIL）（../README.md「使い方」）---
def odbc_run_check(
    name: str, rows: Callable[[], list[tuple[str, str, str]]], message: str, *, write: bool
) -> list[tuple[str, str, str]]:
    try:
        table = rows()
    except Exception as exc:
        if write:
            odbc_write_check(name, [odbc_check_row("query", "FAIL", odbc_classify_error(str(exc)))])
        raise
    if write:
        odbc_write_check(name, table)
    if any(row[1] != "PASS" for row in table):
        raise RuntimeError(message)
    return table


#: 型の検査で流す SQL（自作データの dbo.type_fixture を id の順に取る）。
ODBC_TYPES_SQL = (
    "SELECT id, label, amount, ratio, flag, day, stamp, big FROM dbo.type_fixture ORDER BY id"
)

#: 型の検査で見る列と、期待する種類（../contract/tests/types.json と同じ）。
ODBC_TYPE_COLUMNS = {
    "id": "integer",
    "label": "text",
    "amount": "decimal",
    "ratio": "float",
    "flag": "boolean",
    "day": "date",
    "stamp": "datetime",
    "big": "bigint",
}

#: 種類ごとの、Python の型の確かめ方。
_TYPE_TESTS: dict[str, Callable[[type], bool]] = {
    "integer": lambda t: issubclass(t, int) and not issubclass(t, bool),
    "text": lambda t: issubclass(t, str),
    "decimal": lambda t: issubclass(t, Decimal),
    "float": lambda t: issubclass(t, float),
    "boolean": lambda t: issubclass(t, bool),
    "date": lambda t: issubclass(t, date) and not issubclass(t, datetime),
    "datetime": lambda t: issubclass(t, datetime),
    "bigint": lambda t: issubclass(t, int) and not issubclass(t, bool),
}


# --- 自作データ（dbo.type_fixture）の型と値の検査を、項目ごとの表にする（../contract/tests/types.json）---
def odbc_type_checks(
    columns: list[str], rows: list[tuple], column_types: dict[str, type] | None = None
) -> list[tuple[str, str, str]]:
    # --- 式が真か（例外は偽）（../contract/tests/types.json）---
    def check(test: Callable[[], Any]) -> bool:
        try:
            return bool(test())
        except Exception:  # noqa: BLE001 - 形が違うときは FAIL にする
            return False

    # --- 列名から位置を求め、指定した行の値を返す（../contract/tests/types.json）---
    def cell(index: int, column: str) -> Any:
        return rows[index][columns.index(column)]

    # --- ドライバーの型を使い、無ければ先頭の行の値から型を取る（../contract/tests/types.json）---
    def received_type(column: str) -> type:
        return column_types[column] if column_types is not None else type(cell(0, column))

    names = list(ODBC_TYPE_COLUMNS)
    results = {
        "columns": check(lambda: columns == names),
        "rows": check(lambda: len(rows) == 5),
        **{
            f"{name}:type": check(
                lambda name=name, kind=kind: _TYPE_TESTS[kind](received_type(name))
            )
            for name, kind in ODBC_TYPE_COLUMNS.items()
        },
        "big:exact": check(
            lambda: [cell(0, "big"), cell(4, "big")] == [9007199254740993, -9007199254740993]
        ),
        "nulls": check(lambda: all(cell(2, name) is None for name in ("amount", "day", "big"))),
        "label:quote": check(lambda: cell(1, "label") == 'カンマ,と"引用符"'),
        "amount:value": check(lambda: cell(0, "amount") == Decimal("12.50")),
    }
    details = ["", "", *ODBC_TYPE_COLUMNS.values(), "", "", "", ""]
    return [
        odbc_check_row(name, "PASS" if ok else "FAIL", detail)
        for (name, ok), detail in zip(results.items(), details, strict=True)
    ]


# --- 自作データの型と整数の精度を確かめる（既定で結果を CSV に書く。False は記録をほかで残すとき）（../README.md「確認」）---
def odbc_check_types(*, write: bool = True) -> bool:
    odbc_run_check(
        "types-check",
        lambda: odbc_type_checks(*_query_with_types(ODBC_TYPES_SQL)),
        "自作データの ODBC 型または値が期待と違います。",
        write=write,
    )
    print("SQL SERVER TYPES OK")
    return True


#: 読み取り専用の検査で見る権限と、許されていてよいか（SELECT だけ）。
ODBC_PERMISSIONS = {"SELECT": 1, "INSERT": 0, "UPDATE": 0, "DELETE": 0, "ALTER": 0, "CONTROL": 0}

#: 権限の問い合わせの列名。
_PERMISSION_COLUMNS = ["can_read", *(f"can_{name.lower()}" for name in list(ODBC_PERMISSIONS)[1:])]


# --- 権限の問い合わせの結果を、権限ごとの表にする（形が違えば 1 行の FAIL）（../README.md「確認」）---
def odbc_permission_checks(columns: list[str], rows: list[tuple]) -> list[tuple[str, str, str]]:
    invalid = [odbc_check_row("permissions", "FAIL", "対象表の権限を確認できません")]
    if columns != _PERMISSION_COLUMNS or len(rows) != 1 or len(rows[0]) != len(columns):
        return invalid
    try:
        values = [int(value) for value in rows[0]]
    except (TypeError, ValueError, OverflowError):
        return invalid
    return [
        odbc_check_row(
            name,
            "PASS" if allowed == expected else "FAIL",
            f"allowed={allowed} expected={expected}",
        )
        for (name, expected), allowed in zip(ODBC_PERMISSIONS.items(), values, strict=True)
    ]


# --- 対象表に対する今の権限が、読み取りだけかを調べる（データは変えない。既定で結果を CSV に書く）（../README.md「確認」）---
def odbc_readonly_check(table: str = "dbo.connection_fixture", *, write: bool = True) -> bool:
    sql = "SELECT " + ", ".join(
        f"HAS_PERMS_BY_NAME(?, 'OBJECT', '{permission}') AS {name}"
        for permission, name in zip(ODBC_PERMISSIONS, _PERMISSION_COLUMNS, strict=True)
    )
    odbc_run_check(
        "readonly-check",
        lambda: odbc_permission_checks(*odbc_query(sql, params=[table] * len(ODBC_PERMISSIONS))),
        "対象表の読み取り専用権限を確認できません。",
        write=write,
    )
    print("SQL SERVER READ-ONLY OK")
    return True


# --- 接続の検査（master で SELECT 1。データの有無によらない。既定で結果を CSV に書く。False は記録をほかで残すとき）（../README.md「使い方」）---
def odbc_check(*, write: bool = True) -> bool:
    # --- SELECT 1 の結果の検査（../README.md「使い方」）---
    def rows() -> list[tuple[str, str, str]]:
        columns, result = odbc_query("SELECT 1 AS ok", database="master")
        ok = columns == ["ok"] and result == [(1,)] and not isinstance(result[0][0], bool)
        return [odbc_check_row("select_1", "PASS" if ok else "FAIL")]

    odbc_run_check("check", rows, "SELECT 1 の結果が想定と違います。", write=write)
    print("SQL SERVER ODBC OK")
    return True


# --- 接続の失敗を、生のメッセージを出さずに分類する（../README.md「使い方」）---
def odbc_classify_error(message: str) -> str:
    if re.search(r"certificate|ssl|tls|証明書", message, re.IGNORECASE):
        return "証明書または暗号化設定を確認"
    if re.search(r"login failed|authentication|28000|18456", message, re.IGNORECASE):
        return "認証情報または利用者権限を確認"
    return "接続先・ドライバー・データベース設定を確認"


# --- 段階ごとの診断（接続先・パスワード・生のエラーは出さない。既定で結果を CSV に書く）（../README.md「使い方」）---
def odbc_diagnose(*, write: bool = True) -> list[tuple[str, str, str]]:
    rows: list[tuple[str, str, str]] = []
    try:
        trusted = odbc_trusted()
    except ValueError:
        trusted = False
    password = trusted or bool(os.environ.get("LAB_SQL_PASSWORD"))
    if trusted:
        rows.append(("credentials", "PASS", "パスワードを使わない認証"))
    else:
        rows.append(
            (
                "credentials",
                *(("PASS", "設定済み") if password else ("FAIL", "LAB_SQL_PASSWORD が未設定")),
            )
        )
    packages = odbc.pyodbc is not None
    rows.append(("packages", "PASS" if packages else "FAIL", "pyodbc を確認"))
    settings = odbc_settings()
    try:
        driver_ok = packages and settings["driver"] in odbc.pyodbc.drivers()
    except Exception:
        driver_ok = False
    if not packages:
        rows.append(("driver", "SKIP", "パッケージ未確認"))
    else:
        rows.append(
            (
                "driver",
                *(("PASS", "ドライバーを確認") if driver_ok else ("FAIL", "ODBC ドライバーを確認")),
            )
        )
    match = re.fullmatch(r"tcp:([^,]+),([0-9]+)", settings["server"])
    digits = match.group(2).lstrip("0") if match else ""
    port = int(digits) if 1 <= len(digits) <= 5 else 0
    tcp = 1 <= port <= 65535
    network = False
    if tcp:
        try:
            with socket.create_connection((match.group(1), port), timeout=2):
                network = True
        except Exception:  # noqa: BLE001 - R の tryCatch(error = ) と同じく、どんな失敗も network の FAIL にする
            pass
        rows.append(
            (
                "network",
                *(("PASS", "TCP 接続を確認") if network else ("FAIL", "接続先・ポートを確認")),
            )
        )
    else:
        rows.append(("network", "SKIP", "tcp:host,port 形式以外は未検査"))
    if password and driver_ok and (network or not tcp):
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                odbc_check(write=False)
            rows.append(("connection", "PASS", "ODBC 接続と SELECT 1 を確認"))
        except Exception as exc:
            rows.append(("connection", "FAIL", odbc_classify_error(str(exc))))
    else:
        rows.append(("connection", "SKIP", "前段の検査を確認"))
    print("stage,status,detail")
    for row in rows:
        print(",".join(row))
    if write:
        odbc_write_check("diagnose", rows)
    return rows
