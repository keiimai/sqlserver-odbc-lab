# --- 取得結果を共通の条件で検証する（対：R/odbc-validation.R、../README.md「確認」）---
from __future__ import annotations

import math
import re
from datetime import UTC, date, datetime
from decimal import Decimal
from numbers import Real
from pathlib import Path
from typing import Any

from odbc_output import odbc_write_check

#: 検証条件で使える列の種類。
ODBC_KINDS = ("integer", "number", "text", "boolean", "date", "datetime")

#: 範囲（min・max）を指定できる列の種類。
ODBC_RANGE_KINDS = ("integer", "number", "date", "datetime")


# --- 1 つの値が 0 以上の整数か（件数の条件。真偽値は数えない）（../README.md「確認」）---
def odbc_count_ok(value: Any) -> bool:
    if isinstance(value, float):
        return value >= 0 and value.is_integer()
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


# --- 値が列の種類に合うか（Python の型で 1 つずつ見る。R は列ごとに見る）（../README.md「確認」）---
def odbc_type_ok(value: Any, kind: str) -> bool:
    if kind == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if kind == "number":
        return (
            isinstance(value, (Real, Decimal))
            and not isinstance(value, bool)
            and math.isfinite(value)
        )
    if kind == "text":
        return isinstance(value, str)
    if kind == "boolean":
        return isinstance(value, bool)
    if kind == "date":
        return isinstance(value, date) and not isinstance(value, datetime)
    if kind == "datetime":
        return isinstance(value, datetime)
    return False


# --- 検証条件と取得結果の形を確かめ、列の定義と名前を返す（不正なら止める）（../README.md「確認」）---
def odbc_check_spec(
    columns: list[str], rows: list[tuple], spec: dict
) -> tuple[list[dict], list[str]]:
    definitions = spec.get("columns") if isinstance(spec, dict) else None
    if not isinstance(definitions, list) or not definitions:
        raise ValueError("columns に列の定義が必要です。")
    names = []
    for item in definitions:
        named = isinstance(item, dict) and isinstance(item.get("name"), str) and item["name"]
        if not named or item.get("type") not in ODBC_KINDS:
            raise ValueError("列名または型の定義が不正です。")
        if any(
            item.get(key) is not None and not isinstance(item[key], bool)
            for key in ("required", "unique")
        ):
            raise ValueError("required と unique は真偽値にしてください。")
        if item["type"] not in ODBC_RANGE_KINDS and any(
            item.get(bound) is not None for bound in ("min", "max")
        ):
            raise ValueError("範囲を指定できない型です。")
        names.append(item["name"])
    if len(set(names)) != len(names):
        raise ValueError("検証条件の列名が重複しています。")
    for key in ("min_rows", "max_rows"):
        value = spec.get(key)
        if value is not None and not odbc_count_ok(value):
            raise ValueError("件数の条件は 0 以上の整数にしてください。")
    minimum, maximum = spec.get("min_rows"), spec.get("max_rows")
    if minimum is not None and maximum is not None and minimum > maximum:
        raise ValueError("件数の範囲が不正です。")
    if len(set(columns)) != len(columns):
        raise ValueError("取得結果の列名が不正です。")
    if any(len(row) != len(columns) for row in rows):
        raise ValueError("取得結果の列名または行の長さが不正です。")
    return definitions, names


# --- 重複を数える（NaN は同じキーで扱い、比べられない値は重複として数える）（../README.md「確認」）---
def odbc_count_duplicates(values: list[Any]) -> int:
    seen = set()
    nan_key = object()
    duplicates = 0
    for value in values:
        if (isinstance(value, Real) and value != value) or (
            isinstance(value, Decimal) and value.is_nan()
        ):
            value = nan_key
        try:
            if value in seen:
                duplicates += 1
            seen.add(value)
        except TypeError:
            duplicates += 1
    return duplicates


# --- 日付・日時の範囲を決められた書式で読み、存在しない日を除く（読めなければ None）（../README.md「確認」）---
def odbc_time_limit(limit: Any, kind: str) -> date | datetime | None:
    pattern = r"[0-9]{4}-[0-9]{2}-[0-9]{2}"
    if kind == "datetime":
        pattern += r"[ T][0-9]{2}:[0-9]{2}:[0-9]{2}(?:[.][0-9]{1,6})?"
    if not isinstance(limit, str) or not re.fullmatch(pattern, limit):
        return None
    try:
        return date.fromisoformat(limit) if kind == "date" else datetime.fromisoformat(limit)
    except ValueError:
        return None


# --- 範囲の外の値の数（型の違う値も数える。条件が不正なら止める）（../README.md「確認」）---
def odbc_range_violations(values: list[Any], kind: str, bound: str, limit: Any) -> int:
    try:
        if kind in ("date", "datetime"):
            limit = odbc_time_limit(limit, kind)
            if limit is None:
                raise ValueError
        elif not odbc_type_ok(limit, "number"):
            raise ValueError
        if kind == "datetime":
            limit = limit.replace(tzinfo=UTC)
        violations = 0
        for value in values:
            if not odbc_type_ok(value, kind):
                violations += 1
                continue
            if kind == "datetime" and value.utcoffset() is None:
                value = value.replace(tzinfo=UTC)
            violations += (value < limit) if bound == "min" else (value > limit)
        return violations
    except (ValueError, TypeError, OverflowError):
        raise ValueError("範囲の条件が不正です。") from None


# --- 列・型・欠損・重複・範囲・件数を検証し、値を含まない判定を返す（既定で CSV に書く。False は記録をほかで残すとき）（../README.md「確認」）---
def odbc_validate(columns: list[str], rows: list[tuple], spec: dict, *, write: bool = True) -> dict:
    definitions, names = odbc_check_spec(columns, rows, spec)
    checks: list[dict] = []

    # --- 検査の結果を 1 つ足す（違反が 0 なら PASS）（../README.md「確認」）---
    def add(check: str, column: str, count: int) -> None:
        status = "PASS" if count == 0 else "FAIL"
        checks.append({"check": check, "column": column, "status": status, "violations": count})

    add("columns", "", int(columns != names))
    if spec.get("min_rows") is not None:
        add("min_rows", "", int(len(rows) < spec["min_rows"]))
    if spec.get("max_rows") is not None:
        add("max_rows", "", int(len(rows) > spec["max_rows"]))
    for item in definitions:
        name, kind = item["name"], item["type"]
        if name not in columns:
            continue
        values = [row[columns.index(name)] for row in rows]
        present = [value for value in values if value is not None]
        add("type", name, sum(not odbc_type_ok(value, kind) for value in present))
        if item.get("required"):
            add("required", name, len(values) - len(present))
        if item.get("unique"):
            add("unique", name, odbc_count_duplicates(present))
        for bound in ("min", "max"):
            if item.get(bound) is not None:
                add(bound, name, odbc_range_violations(present, kind, bound, item[bound]))
    ok = all(check["status"] == "PASS" for check in checks)
    result = {"ok": ok, "n_rows": len(rows), "checks": checks}
    if write:
        odbc_write_validation(result)
    return result


# --- 検証の結果を、検査ごとの表にする（CSV に書くため。値は含めない）（../README.md「確認」）---
def odbc_validation_table(result: dict) -> tuple[list[str], list[tuple]]:
    columns = ["check", "column", "status", "violations"]
    rows = [tuple(check[name] for name in columns) for check in result["checks"]]
    return columns, rows


# --- 検証の結果を checks/<時刻>_validation.csv と結果の一覧に書く（項目は「列:検査」）（../README.md「確認」）---
def odbc_write_validation(result: dict) -> Path:
    columns, rows = odbc_validation_table(result)
    items = [f"{row[1]}:{row[0]}" for row in rows]
    return odbc_write_check("validation", rows, columns, items)


# --- 通らなかった検査の名前（「列:検査」をカンマでつなぐ。値は含めない）（../README.md「確認」）---
def odbc_validation_failed(result: dict) -> str:
    return ",".join(
        f"{check['column']}:{check['check']}"
        for check in result["checks"]
        if check["status"] == "FAIL"
    )
