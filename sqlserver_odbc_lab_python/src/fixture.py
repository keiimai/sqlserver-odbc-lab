# --- 見本データを集計する（対：R/fixture.R、../README.md「確認」）---
from __future__ import annotations

import json
import numbers
import re
from collections.abc import Container, Iterable, Mapping, Sequence
from decimal import Decimal
from typing import Any

from odbc import contract_path

#: 集計の結果の表の列（R の fixture_summary() が返す data.frame の列と同じ）。
FIXTURE_SUMMARY_COLUMNS = ["category", "row_count", "total_score"]


# --- 空の取得結果でも、行を読む前に必要な列を確かめる（../README.md「確認」）---
def fixture_require_summary_columns(columns: Container[str]) -> None:
    if "category" not in columns or "score" not in columns:
        missing = [name for name in ("category", "score") if name not in columns]
        raise KeyError("列がありません: " + "・".join(missing))


#: 集計に使う列に欠損があるときのメッセージ。
_MISSING_ERROR = "category か score に欠損があります。"


# --- 取得した値が欠損か確かめる（../README.md「確認」）---
def _fixture_missing(value: Any) -> bool:
    return value is None or (isinstance(value, numbers.Real) and value != value)


# --- score を整数にし、不正な値があれば理由を記録する（../README.md「確認」）---
def _fixture_score(score: Any, issues: dict[str, str]) -> int | None:
    if isinstance(score, str):
        score = score.strip(" \t\r\n")
        if not score:
            issues["empty"] = _MISSING_ERROR
            return None
        if re.fullmatch(r"[+-]?[0-9]+", score) is None:
            issues["score_text"] = "score は整数にしてください。"
            return None
        try:
            score = int(score)
        except ValueError as exc:
            issues.setdefault("conversion", str(exc))
            return None
    if (
        isinstance(score, bool)
        or not isinstance(score, (numbers.Real, Decimal))
        or (isinstance(score, Decimal) and not score.is_finite())
        or not -2147483647 <= score <= 2147483647
        or int(score) != score
    ):
        issues["score_value"] = "score は 32 ビット整数にしてください。"
        return None
    return int(score)


# --- 行を一度だけ読み、R と同じ検査順で最初の失敗理由を選ぶ（../README.md「確認」）---
def _raise_fixture_issues(issues: dict[str, str]) -> None:
    for key in ("missing", "category_type", "empty", "score_text", "conversion", "score_value"):
        if key in issues:
            raise ValueError(issues[key])


# --- category ごとの件数と score の合計（並びは文字コード順で、ロケールによらない）（../README.md「確認」）---
def fixture_summary(rows: Iterable[Mapping[str, Any]]) -> list[tuple[str, int, int]]:
    counts: dict[str, int] = {}
    totals: dict[str, int] = {}
    issues: dict[str, str] = {}
    for row in rows:
        fixture_require_summary_columns(row)
        category, score = row["category"], row["score"]
        if _fixture_missing(category) or _fixture_missing(score):
            issues["missing"] = _MISSING_ERROR
            continue
        if not isinstance(category, str):
            issues["category_type"] = "category は文字列にしてください。"
            continue
        if not category:
            issues["empty"] = _MISSING_ERROR
            continue
        value = _fixture_score(score, issues)
        if value is None:
            continue
        counts[category] = counts.get(category, 0) + 1
        totals[category] = totals.get(category, 0) + value
    _raise_fixture_issues(issues)
    if any(abs(total) > 2147483647 for total in totals.values()):
        raise ValueError("score の合計が 32 ビット整数の範囲外です。")
    return [(category, counts[category], totals[category]) for category in sorted(counts)]


# --- 集計の期待値（R と Python が同じ fixture-summary.json を読む）（../README.md「確認」）---
def fixture_expected() -> list[tuple[str, int, int]]:
    spec = json.loads(contract_path("fixture-summary.json").read_text(encoding="utf-8"))
    return [(row[0], row[1], row[2]) for row in spec["rows"]]


#: 分けて読む集計が求める列（../contract/extract-fixture-filtered.sql の結果の列）。
FIXTURE_COLUMNS = ["fixture_id", "category", "score"]

#: 分けて読む集計の表の列（R の fixture_chunk_table() が返す data.frame の列と同じ）。
FIXTURE_CHUNK_COLUMNS = ["n_rows", "missing_score", "min_score", "max_score"]


# --- 分けて読む集計の始まりの値（行数・score の欠損の数・最小・最大）（../README.md「確認」）---
def fixture_chunk_start() -> dict[str, Any]:
    return {"n_rows": 0, "missing_score": 0, "min_score": None, "max_score": None}


# --- 1 つの部分を、分けて読む集計に足す（列が違えば止める。部分そのものは持たない）（../README.md「確認」）---
def fixture_chunk_add(
    summary: Mapping[str, Any], columns: Sequence[str], rows: Sequence[Sequence[Any]]
) -> dict[str, Any]:
    if list(columns) != FIXTURE_COLUMNS:
        raise ValueError("列が一致しません。")
    scores = []
    issues: dict[str, str] = {}
    for row in rows:
        score = row[2]
        if _fixture_missing(score):
            continue
        value = _fixture_score(score, issues)
        if value is not None:
            scores.append(value)
    _raise_fixture_issues(issues)
    updated = dict(summary)
    updated["n_rows"] += len(rows)
    updated["missing_score"] += len(rows) - len(scores)
    if scores:
        low, high = summary["min_score"], summary["max_score"]
        updated["min_score"] = min(scores if low is None else [*scores, low])
        updated["max_score"] = max(scores if high is None else [*scores, high])
    return updated


# --- 分けて読む集計を 1 行の表にする（score が 1 つも無ければ、最小と最大は欠損）（../README.md「確認」）---
def fixture_chunk_table(summary: Mapping[str, Any]) -> tuple[list[str], list[tuple[Any, ...]]]:
    return FIXTURE_CHUNK_COLUMNS, [tuple(summary[name] for name in FIXTURE_CHUNK_COLUMNS)]
