# --- 取得結果の検証と列・型のテスト（対：tests/testthat/test-odbc-validation.R、README.md「テスト」）---
from __future__ import annotations

import json
import os
from datetime import date, datetime
from pathlib import Path
from types import SimpleNamespace

import pytest

import odbc_schema
import odbc_validation
from odbc import contract_path, odbc_query
from odbc_schema import odbc_describe
from odbc_stages import odbc_stage_validation
from odbc_validation import odbc_validate, odbc_validation_failed, odbc_validation_table

pytestmark = pytest.mark.usefixtures("checks_dir")


# --- 自作データの検証条件（../contract/fixture-validation.json）---
def _spec():
    return json.loads(contract_path("fixture-validation.json").read_text(encoding="utf-8"))


# --- 共通の入力例で、検証の判定が期待どおりになる（../contract/tests/validation-cases.json）---
def test_common_validation_cases():
    cases = json.loads(contract_path("tests", "validation-cases.json").read_text(encoding="utf-8"))[
        "cases"
    ]
    for case in cases:
        result = odbc_validate(["fixture_id", "category", "score"], case["rows"], _spec())
        failures = [
            f"{c['column']}:{c['check']}" for c in result["checks"] if c["status"] == "FAIL"
        ]
        assert failures == case["failures"], case["name"]
        assert result["ok"] == (not failures)
    assert not odbc_validate(["score", "category", "fixture_id"], [], _spec())["ok"]
    with pytest.raises(ValueError, match="^取得結果の列名が不正です。$"):
        odbc_validate(["fixture_id"] * 2, [(1, 2)], _spec())
    with pytest.raises(ValueError, match="^取得結果の列名または行の長さが不正です。$"):
        odbc_validate(["fixture_id", "category"], [(1,)], _spec())
    with pytest.raises(ValueError, match="columns"):
        odbc_validate([], [], {"columns": []})


# --- 整数値の件数と省略可能な null を受け、列定義には配列を求める（README.md「テスト」）---
def test_optional_validation_conditions_and_column_array():
    column = {"name": "x", "type": "text"}
    spec = {"columns": [column]}
    rows = [("a",)]
    assert odbc_validate(["x"], rows, {**spec, "min_rows": 1.0, "max_rows": 1.0}, write=False)["ok"]
    for bad in (1.5, -1, float("inf"), True):
        with pytest.raises(ValueError, match="件数の条件"):
            odbc_validate(["x"], rows, {**spec, "max_rows": bad}, write=False)
    optional = {
        "columns": [{**column, "required": None, "unique": None, "min": None, "max": None}],
        "min_rows": None,
        "max_rows": None,
    }
    assert odbc_validate(["x"], rows, optional, write=False) == odbc_validate(
        ["x"], rows, spec, write=False
    )
    with pytest.raises(ValueError, match="^columns に列の定義が必要です。$"):
        odbc_validate(["x"], rows, {"columns": {"first": column}}, write=False)


# --- 検証 JSON の最上位がオブジェクトでなければ columns の診断で止まる（README.md「テスト」）---
def test_stage_rejects_non_object_validation_json(tmp_path):
    path = tmp_path / "spec.json"
    for document in ("null", "[]", "42", '"x"', "true"):
        path.write_text(document, encoding="utf-8")
        with pytest.raises(ValueError, match="^columns に列の定義が必要です。$"):
            odbc_stage_validation(["x"], [(1,)], path)


# --- NaN は型・範囲・重複、欠損は必須の検査に含める（README.md「テスト」）---
@pytest.mark.parametrize("kind", ["number", "integer"])
def test_nan_violates_type_range_and_uniqueness_and_null_violates_required(kind):
    spec = {"columns": [{"name": "x", "type": kind, "required": True, "unique": True, "min": 0}]}
    for values, expected in (
        ([float("nan")], (1, 0, 0, 1)),
        ([None], (0, 1, 0, 0)),
        ([float("nan"), float("nan"), None, None], (2, 2, 1, 2)),
    ):
        result = odbc_validate(["x"], [(value,) for value in values], spec, write=False)
        counts = {check["check"]: check["violations"] for check in result["checks"]}
        assert (counts["type"], counts["required"], counts["unique"], counts["min"]) == expected


# --- 時刻帯付き日時を UTC の上下限と同じ時点で比較する（README.md「テスト」）---
def test_datetime_with_offset_compares_against_utc_bounds():
    rows = [(datetime.fromisoformat("2026-11-26T12:00:00+09:00"),)]
    column = {"name": "x", "type": "datetime", "min": "2026-11-26 03:00:00"}
    column["max"] = column["min"]
    spec = {"columns": [column]}
    assert odbc_validate(["x"], rows, spec, write=False)["ok"]
    column["min"] = "2026-11-26 03:00:01"
    assert odbc_validation_failed(odbc_validate(["x"], rows, spec, write=False)) == "x:min"
    column["min"] = "2026-11-26 12:00:00+09:00"
    with pytest.raises(ValueError, match="範囲の条件が不正"):
        odbc_validate(["x"], rows, spec, write=False)


# --- 型の名前が 1 つの文字でなければ止める（JSON の ["integer"] も通さない。R と同じ）（README.md「テスト」）---
def test_type_name_must_be_text():
    spec = json.loads('{"columns":[{"name":"x","type":["integer"]}]}')
    with pytest.raises(ValueError, match="^列名または型の定義が不正です。$"):
        odbc_validate(["x"], [(1,)], spec, write=False)


# --- 日付・日時の範囲の文字を決まった書式で読み、読めなければ None を返す（R は NA）（README.md「テスト」）---
def test_time_limit_reads_fixed_formats():
    assert odbc_validation.odbc_time_limit("2026-01-02", "date") == date(2026, 1, 2)
    assert odbc_validation.odbc_time_limit("2026-01-02T03:04:05.5", "datetime") == datetime(
        2026, 1, 2, 3, 4, 5, 500000
    )
    for bad in ("2026-02-30", "20260102", "2026-01-02 ", 20260102, None):
        assert odbc_validation.odbc_time_limit(bad, "date") is None, bad
    assert odbc_validation.odbc_time_limit("2026-01-02T24:00:00", "datetime") is None


# --- 実接続: SQL Server の型と Python の型を調べ、結果を検証する（README.md「テスト」）---
@pytest.mark.skipif(os.getenv("LAB_SQL_INTEGRATION") != "1", reason="実接続は明示的に有効にする")
def test_live_schema_and_validation():
    sql = contract_path("extract-fixture-filtered.sql").read_text(encoding="utf-8")
    metadata_sql = contract_path("describe-fixture.sql").read_text(encoding="utf-8")
    schema = odbc_describe(
        sql, params=[0], metadata_sql=metadata_sql, metadata_params="@minimum int"
    )
    assert [x["name"] for x in schema] == ["fixture_id", "category", "score"]
    assert [x["sql_type"] for x in schema] == ["int", "varchar(8)", "int"]
    assert [x["language_type"] for x in schema] == ["builtins.int", "builtins.str", "builtins.int"]
    columns, rows = odbc_query(sql, params=[0])
    assert odbc_validate(columns, rows, _spec())["ok"]
    empty = odbc_describe(sql, params=[99])
    assert all(x["sql_type"] is None for x in empty)
    with pytest.raises(ValueError, match="一致しません"):
        odbc_describe(sql, params=[0], metadata_sql="SELECT 1 AS other")


# --- 日付の範囲の正常・異常（../contract/tests/validation-date-cases.json）---
def test_date_range_common_cases():
    fixture = json.loads(
        contract_path("tests", "validation-date-cases.json").read_text(encoding="utf-8")
    )
    for case in fixture["cases"]:
        rows = [(date.fromisoformat(v) if v is not None else None,) for v in case["days"]]
        result = odbc_validate(["day"], rows, fixture["spec"])
        assert [
            f"{c['column']}:{c['check']}" for c in result["checks"] if c["status"] == "FAIL"
        ] == case["failures"]


# --- 日付と日時の上下限を共通の条件で判定する（../contract/tests/validation-date-cases.json）---
def test_date_and_datetime_bounds():
    fixture = json.loads(
        contract_path("tests", "validation-date-cases.json").read_text(encoding="utf-8")
    )
    for case in fixture["bounds"]:
        parse = date.fromisoformat if case["type"] == "date" else datetime.fromisoformat
        rows = [(parse(case["value"]),)]
        spec = {"columns": [{"name": "x", "type": case["type"], case["bound"]: case["limit"]}]}
        if case["result"] == "ERROR":
            with pytest.raises(ValueError, match="^範囲の条件が不正です。$"):
                odbc_validate(["x"], rows, spec, write=False)
        else:
            result = odbc_validate(["x"], rows, spec, write=False)
            assert result["checks"][-1]["status"] == case["result"]


# --- 大きな整数を、整数としても数値としても扱う（README.md「テスト」）---
def test_large_integer_is_integer_and_number():
    for kind in ("integer", "number"):
        spec = {"columns": [{"name": "big", "type": kind, "required": True}]}
        assert odbc_validate(["big"], [(9007199254740993,)], spec)["ok"]


# --- BIGINT を小数の上下限と両端の整数で正確に比較する（README.md「テスト」）---
@pytest.mark.parametrize("kind", ["integer", "number"])
def test_bigint_range_compares_fractional_limits_and_endpoints_exactly(kind):
    values = [-(2**63) + 1, -(2**53) - 1, -1, 1, 2**53 + 1, 2**63 - 1, None]
    for limit, below, above in (
        (-1.5, 2, 4),
        (1.5, 4, 2),
        (-(2.0**53), 2, 4),
        (2.0**53, 4, 2),
        (-(2.0**63), 0, 6),
        (2.0**63, 6, 0),
        (values[0], 0, 5),
        (values[5], 5, 0),
    ):
        column = {"name": "x", "type": kind, "min": limit, "max": limit, "required": True}
        result = odbc_validate(
            ["x"], [(value,) for value in values], {"columns": [column]}, write=False
        )
        counts = {check["check"]: check["violations"] for check in result["checks"]}
        assert (counts["type"], counts["required"]) == (0, 1)
        assert (counts["min"], counts["max"]) == (below, above)


# --- 検証の結果を、検査ごとの表（check・column・status・violations）にする（README.md「テスト」）---
def test_validation_table():
    result = odbc_validate(
        ["fixture_id", "category", "score"], [(1, "a", 3), (1, None, 9)], _spec()
    )
    columns, rows = odbc_validation_table(result)
    assert columns == ["check", "column", "status", "violations"]
    assert [row[3] for row in rows if row[0] == "unique"] == [1]
    assert [row[2] for row in rows if row[0] == "max" and row[1] == "score"] == ["FAIL"]


# --- 通らなかった検査の名前は「列:検査」をカンマでつなぐ（README.md「テスト」）---
def test_failed_check_names():
    good = [(1, "alpha", 3), (2, "beta", 8), (3, "alpha", 4)]
    columns = ["fixture_id", "category", "score"]
    assert odbc_validation_failed(odbc_validate(columns, good, _spec())) == ""
    bad = [good[0], good[0]]
    assert odbc_validation_failed(odbc_validate(columns, bad, _spec())) == (
        ":min_rows,fixture_id:unique"
    )


# --- 検証は既定で、結果を checks/<時刻>_validation.csv と結果の一覧に書く（R も同じバイト）（README.md「テスト」）---
def test_validation_writes_csv_by_default(
    checks_dir: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    columns = ["fixture_id", "category", "score"]
    bad = [(1, "alpha", 3), (1, "alpha", 3)]
    odbc_validate(columns, bad, _spec())
    assert "[odbc] 結果:" in capsys.readouterr().err
    (written,) = checks_dir.glob("*_validation.csv")
    assert written.read_text(encoding="utf-8-sig").splitlines()[:3] == [
        '"check","column","status","violations"',
        '"columns","","PASS",0',
        '"min_rows","","FAIL",1',
    ]
    results = (checks_dir.parent / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()
    assert results[1].split(",")[1:4] == [
        '"validation"',
        '"FAIL"',
        '":min_rows・fixture_id:unique"',
    ]
    odbc_validate(columns, bad, _spec(), write=False)
    assert len(list(checks_dir.glob("*_validation.csv"))) == 1


# --- 件数の条件は 0 以上の整数だけを受け、重複は欠損を除いた重なりの数を数える（README.md「テスト」）---
def test_count_conditions_and_duplicates():
    assert odbc_validation.odbc_count_ok(0)
    assert odbc_validation.odbc_count_ok(3)
    for bad in (-1, 1.5, None, float("inf"), "3", [1, 2], True):
        assert not odbc_validation.odbc_count_ok(bad)
    assert odbc_validation.odbc_count_duplicates([1, 1, 2, 1]) == 2
    assert odbc_validation.odbc_count_duplicates([]) == 0


# --- 型の確認は、結果を返さない SQL と、形の違う型情報で止まる（接続と取得は差し替える）（README.md「テスト」）---
def test_describe_stops_on_no_result_set_and_bad_metadata(monkeypatch: pytest.MonkeyPatch):
    names = ["fixture_id", "category", "score"]
    closed = []
    cursor = SimpleNamespace(
        description=[(name, kind) for name, kind in zip(names, (int, str, int), strict=True)],
        execute=lambda sql, *params: None,
        close=lambda: closed.append("cursor"),
    )
    connection = SimpleNamespace(cursor=lambda: cursor, close=lambda: closed.append("connection"))
    monkeypatch.setattr(odbc_schema, "odbc_connect", lambda database=None: connection)
    metadata = (
        ["name", "system_type_name", "is_nullable", "is_hidden"],
        [
            ("fixture_id", "int", False, False),
            ("category", "varchar(8)", False, False),
            ("score", "int", True, False),
        ],
    )

    # --- 型の問い合わせに見本のメタデータを返す（README.md「テスト」）---
    def read_metadata(*args, **kwargs):
        assert closed == ["cursor", "connection"]
        return metadata

    monkeypatch.setattr(odbc_schema, "odbc_query", read_metadata)
    schema = odbc_schema.odbc_describe("SELECT fixture_id, category, score FROM t")
    expected_columns = ["ordinal", "name", "sql_type", "language_type", "nullable"]
    assert list(schema[0]) == odbc_schema.ODBC_SCHEMA_COLUMNS == expected_columns
    assert [entry["sql_type"] for entry in schema] == ["int", "varchar(8)", "int"]
    assert [entry["language_type"] for entry in schema] == [
        "builtins.int",
        "builtins.str",
        "builtins.int",
    ]
    assert [entry["nullable"] for entry in schema] == [False, False, True]
    metadata[1][0] = ("fixture_id", "int", None, False)
    closed.clear()
    assert odbc_schema.odbc_describe("SELECT 1")[0]["nullable"] is None
    metadata[1][0] = ("fixture_id", "int", None, None)
    closed.clear()
    with pytest.raises(ValueError, match="^SQL Server の型情報と取得結果の列が一致しません。$"):
        odbc_schema.odbc_describe("SELECT 1")
    monkeypatch.setattr(odbc_schema, "odbc_query", lambda *a, **k: (["name"], [("fixture_id",)]))
    with pytest.raises(ValueError, match="型情報を取得できません"):
        odbc_schema.odbc_describe("SELECT 1")
    cursor.description = None
    closed.clear()
    with pytest.raises(ValueError, match="結果セット"):
        odbc_schema.odbc_describe("EXEC x")
    assert closed == ["cursor", "connection"]


# --- 検証条件のキーは名前の完全一致で読む（minimum は min として効かない。R と同じ）（README.md「テスト」）---
def test_spec_keys_are_matched_exactly() -> None:
    spec = {"columns": [{"name": "score", "type": "integer", "minimum": 99}]}
    result = odbc_validate(["score"], [(1,), (2,), (3,)], spec, write=False)
    assert "min" not in [check["check"] for check in result["checks"]]
    assert result["ok"]
