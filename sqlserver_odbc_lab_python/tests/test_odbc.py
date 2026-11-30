# --- 接続・取得・CSV・集計のテスト（対：tests/testthat/test-odbc.R、README.md「テスト」）---
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from unittest.mock import MagicMock, Mock
from zoneinfo import ZoneInfo

import pytest
import yaml

#: リポジトリのルート（このファイルは <root>/tests/ にある）。
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "src"))

import check  # noqa: E402

import fixture  # noqa: E402
import odbc  # noqa: E402
import odbc_checks as checks  # noqa: E402
import odbc_output  # noqa: E402
import odbc_stages  # noqa: E402
import odbc_verify  # noqa: E402


# --- 共通の入力例で集計結果と入力エラーを確かめる（../contract/tests/fixture-summary-cases.json）---
def test_shared_fixture_summary_cases() -> None:
    cases = json.loads(
        odbc.contract_path("tests", "fixture-summary-cases.json").read_text(encoding="utf-8")
    )["cases"]
    for case in cases:
        if case.get("error"):
            with pytest.raises((KeyError, ValueError), match=".+"):
                fixture.fixture_summary(case["rows"])
        else:
            assert fixture.fixture_summary(case["rows"]) == [
                tuple(row) for row in case["expected"]
            ], case["name"]


# --- 約束事の見本（../contract/tests/types.json）を、Python の型の行にする（README.md「テスト」）---
def golden_types() -> tuple[list[str], list[list[object]]]:
    spec = json.loads(odbc.contract_path("tests", "types.json").read_text(encoding="utf-8"))
    convert = {
        "integer": int,
        "text": str,
        "decimal": Decimal,
        "float": float,
        "boolean": bool,
        "date": date.fromisoformat,
        "datetime": datetime.fromisoformat,
        "bigint": int,
    }
    kinds = [column["type"] for column in spec["columns"]]
    rows = [
        [
            None if value is None else convert[kind](value)
            for kind, value in zip(kinds, row, strict=True)
        ]
        for row in spec["rows"]
    ]
    return [column["name"] for column in spec["columns"]], rows


# --- 接続の既定は約束事から読み、証明書はラボの接続先だけ信頼する（README.md「テスト」）---
def test_settings_come_from_contract(monkeypatch: pytest.MonkeyPatch) -> None:
    defaults = odbc.contract_connection()
    monkeypatch.delenv("LAB_TRUST_SERVER_CERTIFICATE", raising=False)
    monkeypatch.setenv("LAB_SQL_SERVER", defaults["container_server"])
    assert odbc.odbc_settings()["trust_server_certificate"] == "yes"
    monkeypatch.setenv("LAB_SQL_SERVER", defaults["container_server"] + "\n")
    assert odbc.odbc_settings()["trust_server_certificate"] == "no"
    monkeypatch.setenv("LAB_TRUST_SERVER_CERTIFICATE", "yes")
    assert odbc.odbc_settings()["trust_server_certificate"] == "yes"
    monkeypatch.delenv("LAB_TRUST_SERVER_CERTIFICATE")
    monkeypatch.setenv("LAB_SQL_SERVER", "tcp:db.example.org,1433")
    assert odbc.odbc_settings()["trust_server_certificate"] == "no"
    for name in ("LAB_SQL_SERVER", "LAB_SQL_DATABASE", "LAB_SQL_USER", "LAB_ODBC_DRIVER"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("LAB_SQL_PORT", "15000")
    settings = odbc.odbc_settings()
    assert settings["server"] == f"tcp:{defaults['host']},15000"
    assert (settings["database"], settings["uid"], settings["driver"]) == (
        defaults["database"],
        defaults["user"],
        defaults["driver"],
    )
    assert settings["trust_server_certificate"] == "yes"


# --- 独自のラボ接続先パターンを接続先全体と照合する（README.md「テスト」）---
def test_custom_local_server_pattern_matches_the_whole_server(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    defaults = odbc.contract_connection()
    defaults["local_server_pattern"] = "sql|sqlserver|dev.*"
    (tmp_path / "connection.yaml").write_text(yaml.safe_dump(defaults), encoding="utf-8")
    monkeypatch.setenv("LAB_CONTRACT_DIR", str(tmp_path))
    monkeypatch.delenv("LAB_TRUST_SERVER_CERTIFICATE", raising=False)
    servers = {
        "yes": ("sql", "sqlserver", "dev01"),
        "no": ("tcp:sqlserver,1433", "prefix-sqlserver", "sql-backup", "sqlserver\n", "dev\n01"),
    }
    for trust, candidates in servers.items():
        for server in candidates:
            monkeypatch.setenv("LAB_SQL_SERVER", server)
            assert odbc.odbc_settings()["trust_server_certificate"] == trust


# --- compose.yaml の接続の既定が、約束事と食い違わない（README.md「テスト」）---
def test_compose_defaults_match_contract() -> None:
    defaults = odbc.contract_connection()
    own = yaml.safe_load((ROOT / "compose.yaml").read_text(encoding="utf-8"))
    environment = own["services"]["jupyter"]["environment"]
    server = defaults["container_server"]
    assert environment["LAB_SQL_SERVER"] == f"${{LAB_SQL_SERVER:-{server}}}"
    assert environment["LAB_SQL_DATABASE"] == f"${{LAB_SQL_DATABASE:-{defaults['database']}}}"
    db_compose = odbc.contract_path("..", "sqlserver", "compose.yaml")
    if not db_compose.is_file():
        pytest.skip(
            "../sqlserver が見えない（LAB_CONTRACT_DIR で約束事を別の場所に置いたときなど）"
        )
    db = yaml.safe_load(db_compose.read_text("utf-8"))
    port = f"${{LAB_PUBLISH_ADDRESS:-127.0.0.1}}:${{LAB_SQL_PORT:-{defaults['port']}}}:1433"
    assert db["services"]["sqlserver"]["ports"][0] == port


# --- compose.yaml の時刻帯とスレッド数が、約束事と食い違わない（README.md「テスト」）---
def test_compose_runtime_matches_contract() -> None:
    runtime = yaml.safe_load(odbc.contract_path("runtime.yaml").read_text(encoding="utf-8"))
    own = yaml.safe_load((ROOT / "compose.yaml").read_text(encoding="utf-8"))
    environment = own["services"]["jupyter"]["environment"]
    assert environment["TZ"] == runtime["timezone"]
    for name in runtime["thread_variables"]:
        assert environment[name] == str(runtime["threads"]), name


# --- パスワードが無ければ接続しない（README.md「テスト」）---
def test_connect_needs_password(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("LAB_SQL_PASSWORD", raising=False)
    with pytest.raises(RuntimeError, match="LAB_SQL_PASSWORD"):
        odbc.odbc_connect()


# --- database を渡せば、空でも設定のデータベースより先に使う（README.md「テスト」）---
def test_connect_uses_database_override_even_when_empty(monkeypatch: pytest.MonkeyPatch) -> None:
    connect = Mock()
    monkeypatch.setattr(odbc, "pyodbc", SimpleNamespace(connect=connect))
    monkeypatch.setenv("LAB_SQL_PASSWORD", "test")
    monkeypatch.delenv("LAB_ODBC_EXTRA", raising=False)
    odbc.odbc_connect(database="")
    fields = connect.call_args.args[0].split(";")
    assert "DATABASE={}" in fields
    assert "PWD={test}" in fields


# --- 接続の検査は master で SELECT 1 を確かめる（README.md「テスト」）---
def test_check_runs_select_1_on_master(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str], checks_dir: Path, read_csv
) -> None:
    seen = {}

    # --- 流した SQL とデータベースを覚え、SELECT 1 の結果を返す odbc_query() の代わり（README.md「テスト」）---
    def fake(sql: str, database: str | None = None):
        seen.update(sql=sql, database=database)
        return ["ok"], [(1,)]

    monkeypatch.setattr(checks, "odbc_query", fake)
    assert checks.odbc_check(write=False)
    assert seen["database"] == "master"
    assert "SQL SERVER ODBC OK" in capsys.readouterr().out
    monkeypatch.setattr(checks, "odbc_query", Mock(return_value=(["ok"], [(0,)])))
    with pytest.raises(RuntimeError, match="SELECT 1"):
        checks.odbc_check(write=False)
    checks.odbc_query.assert_called_once_with("SELECT 1 AS ok", database="master")
    monkeypatch.setattr(checks, "odbc_query", Mock(return_value=(["ok"], [(1.5,)])))
    with pytest.raises(RuntimeError, match="SELECT 1"):
        checks.odbc_check(write=False)
    checks.odbc_query.assert_called_once_with("SELECT 1 AS ok", database="master")
    monkeypatch.setattr(checks, "odbc_query", Mock(return_value=(["other"], [(1,)])))
    with pytest.raises(RuntimeError, match="SELECT 1"):
        checks.odbc_check(write=False)
    checks.odbc_query.assert_called_once_with("SELECT 1 AS ok", database="master")
    monkeypatch.setattr(checks, "odbc_query", Mock(return_value=(["ok"], [(True,)])))
    with pytest.raises(RuntimeError, match="SELECT 1"):
        checks.odbc_check()
    (written,) = checks_dir.glob("*_check.csv")
    assert [(row["check"], row["status"]) for row in read_csv(written)] == [("select_1", "FAIL")]


# --- 見本の値を書いた CSV が、見本の CSV とバイト単位で同じになる（README.md「テスト」）---
def test_golden_types_are_written_byte_for_byte(tmp_path: Path) -> None:
    columns, rows = golden_types()
    path = odbc_output.contract_write_csv(tmp_path / "types.csv", columns, rows)
    assert path.read_bytes() == odbc.contract_path("tests", "types.csv").read_bytes()


# --- 集計の期待値を書き直すと、元のファイルと同じバイトになる（README.md「テスト」）---
def test_expected_summary_is_written_byte_for_byte(tmp_path: Path) -> None:
    path = odbc_output.contract_write_csv(
        tmp_path / "summary.csv",
        ["category", "row_count", "total_score"],
        fixture.fixture_expected(),
    )
    expected = odbc.contract_path("tests", "fixture-summary.csv")
    assert path.read_bytes() == expected.read_bytes()


# --- 数は 15 桁の %g、日時は壁時計、書けない型と有限でない数は止める（README.md「テスト」）---
def test_csv_field_rules() -> None:
    fields = [odbc_output.contract_csv_field(x) for x in (0.0001, 1e15, 1 / 3, -0.5, None)]
    assert fields == ["0.0001", "1e+15", "0.333333333333333", "-0.5", ""]
    with pytest.raises(ValueError, match="有限でない"):
        odbc_output.contract_csv_field(float("inf"))
    with pytest.raises(TypeError, match="書けない型"):
        odbc_output.contract_csv_field(b"x")
    stamp = datetime(2026, 1, 2, 3, 4, 5, 999999)
    assert odbc_output.contract_csv_field(stamp) == "2026-01-02 03:04:05.999999"
    tokyo = datetime(2026, 1, 2, 3, 4, 5, tzinfo=ZoneInfo("Asia/Tokyo"))
    assert odbc_output.contract_csv_field(tokyo) == "2026-01-02 03:04:05"


# --- 書けない値がある列を報告し、指定された見出しを保つ（README.md「テスト」）---
def test_csv_column_names_and_errors(tmp_path: Path) -> None:
    path = tmp_path / "data.csv"
    for value in (
        float("inf"),
        -float("inf"),
        Decimal("Infinity"),
        Decimal("NaN"),
        Decimal("sNaN"),
    ):
        with pytest.raises(ValueError, match="^score 列に有限でない数があります。$"):
            odbc_output.contract_write_csv(path, ["a b", "score"], [(1, value)])
    with pytest.raises(ValueError) as conversion:
        float(Decimal("sNaN"))
    with pytest.raises(ValueError) as unnamed:
        odbc_output.contract_csv_field(Decimal("sNaN"))
    assert unnamed.value.args == conversion.value.args
    with pytest.raises(TypeError, match="^score 列は CSV に書けない型です（bytes）。$"):
        odbc_output.contract_write_csv(path, ["a b", "score"], [(1, b"x")])
    assert not path.exists()
    odbc_output.contract_write_csv(path, ["a b", "score"], [(1, 2)])
    assert path.read_bytes() == '"a b","score"\n1,2\n'.encode("utf-8-sig")


# --- 取得した表を約束事の CSV に書くと、見本と同じバイトになる（README.md「テスト」）---
def test_fetched_rows_are_written_like_golden(tmp_path: Path) -> None:
    columns = ["fixture_id", "category", "score"]
    rows = [(1, "alpha", 3), (2, "beta", 8), (3, "alpha", 4)]
    dest = odbc_output.contract_write_csv(tmp_path / "fixture.csv", columns, rows)
    assert dest.read_bytes() == odbc.contract_path("tests", "fixture.csv").read_bytes()


# --- 見出しと列数の違う行は書かない（README.md「テスト」）---
def test_write_csv_rejects_mismatched_row_length(tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="列数"):
        odbc_output.contract_write_csv(tmp_path / "bad.csv", ["a", "b"], [(1,)])


# --- 集計は文字コード順で、約束事の期待値と同じになる（README.md「テスト」）---
def test_summary_is_sorted_and_matches_contract(
    read_csv,
) -> None:
    sample = odbc.contract_path("tests", "fixture.csv")
    rows = read_csv(sample)
    assert fixture.fixture_summary(reversed(rows)) == fixture.fixture_expected()
    for row, names in (
        ({"category": "alpha"}, "score"),
        ({"score": 3}, "category"),
        ({}, "category・score"),
    ):
        with pytest.raises(KeyError) as error:
            fixture.fixture_summary(iter([row]))
        assert error.value.args == ("列がありません: " + names,)
    with pytest.raises(ValueError, match="欠損"):
        fixture.fixture_summary([{"category": "alpha", "score": ""}])


# --- 複数の違反を含む入力でも、行順によらず、列の優先順で理由を知らせる（README.md「テスト」）---
def test_summary_reports_input_errors_in_column_order() -> None:
    with pytest.raises(ValueError, match="^category は文字列にしてください。$"):
        fixture.fixture_summary(iter([{"category": 1, "score": ""}]))
    for scores in (["abc", None], [None, "abc"]):
        with pytest.raises(ValueError, match="^category か score に欠損があります。$"):
            fixture.fixture_summary({"category": "x", "score": score} for score in scores)


# --- 整数文字列には Python の既存の桁数制限を使い、列の欠損は先に報告する（README.md「テスト」）---
def test_summary_preserves_integer_string_limit() -> None:
    limit = sys.get_int_max_str_digits()
    try:
        sys.set_int_max_str_digits(4300)
        padded = "0" * 4999 + "3"
        with pytest.raises(ValueError) as conversion:
            int(padded)
        with pytest.raises(ValueError) as direct:
            fixture.fixture_summary([{"category": "x", "score": padded}])
        assert direct.value.args == conversion.value.args
        for scores in ((padded, None), (None, padded)):
            with pytest.raises(ValueError, match="^category か score に欠損があります。$"):
                fixture.fixture_summary({"category": "x", "score": score} for score in scores)
        sys.set_int_max_str_digits(0)
        assert fixture.fixture_summary([{"category": "x", "score": padded}]) == [("x", 1, 3)]
    finally:
        sys.set_int_max_str_digits(limit)


# --- 文字列の空白、NaN、SQL DECIMAL の整数値を検査する（README.md「テスト」）---
def test_summary_whitespace_and_numeric_scores() -> None:
    for score in (" \t\r\n3\n\r\t ", Decimal("3.0")):
        assert fixture.fixture_summary([{"category": "a", "score": score}]) == [("a", 1, 3)]
    with pytest.raises(ValueError, match="^score は整数にしてください。$"):
        fixture.fixture_summary([{"category": "a", "score": "　3　"}])
    with pytest.raises(ValueError, match="^category か score に欠損があります。$"):
        fixture.fixture_summary([{"category": "a", "score": float("nan")}])
    for score in (
        float("inf"),
        -float("inf"),
        Decimal("3.1"),
        Decimal("2147483648"),
        Decimal("3.00000000000000000000000000000001"),
    ):
        with pytest.raises(ValueError, match="^score は 32 ビット整数にしてください。$"):
            fixture.fixture_summary([{"category": "a", "score": score}])


# --- SQL BIGINT の score を変換前の値と欠損で判定する（README.md「テスト」）---
def test_summary_sql_bigint_score() -> None:
    for score in (-(2**31) + 1, 3, 2**31 - 1):
        assert fixture.fixture_summary([{"category": "x", "score": score}]) == [("x", 1, score)]
    for score in (-(2**31), 2**31, -(2**53) - 1, 2**53 + 1):
        with pytest.raises(ValueError, match="^score は 32 ビット整数にしてください。$"):
            fixture.fixture_summary([{"category": "x", "score": score}])
    with pytest.raises(ValueError, match="^category か score に欠損があります。$"):
        fixture.fixture_summary([{"category": "x", "score": None}])


# --- 空の取得結果も、集計段から見出しのある CSV を出す（README.md「テスト」）---
def test_stage_summary_empty_result_csv(tmp_path: Path) -> None:
    path = tmp_path / "summary.csv"

    # --- 集計の結果を CSV に書く（README.md「テスト」）---
    def write_totals(rows):
        odbc_output.contract_write_csv(path, ["category", "row_count", "total_score"], rows)

    result = odbc_stages.odbc_stage_summary(["category", "score"], [], write_totals)
    assert result == {"status": "FAIL", "detail": "期待値と違う", "value": []}
    assert path.read_text(encoding="utf-8-sig") == '"category","row_count","total_score"\n'


# --- 集計する列の重複は、行を読んだりコールバックへ渡したりする前に検出する（README.md「テスト」）---
def test_stage_summary_rejects_duplicate_required_columns() -> None:
    collect = Mock()
    for duplicate, value in (("category", "y"), ("score", 9)):
        columns = ["category", "score", duplicate]
        for rows in ([("x", 1, value)], []):
            with pytest.raises(ValueError, match="^取得結果の列名が不正です。$"):
                odbc_stages.odbc_stage_summary(columns, rows, collect)
            collect.assert_not_called()
    result = odbc_stages.odbc_stage_summary(
        ["category", "score", "extra", "extra"], [("x", 1, 1, 9)], collect
    )
    assert result["value"] == [("x", 1, 1)]
    collect.assert_called_once_with(result["value"])


# --- 分割して数えた大きい件数を、まとめて読んだ件数と照合し CSV にも正確に書く（README.md「テスト」）---
@pytest.mark.parametrize("start", [2**31 - 1, 2**53, 2**63 - 2])
def test_stage_chunk_large_count_csv(start: int, tmp_path: Path, monkeypatch) -> None:
    # --- 分割集計を上限直前の件数で始める（README.md「テスト」）---
    def seeded():
        return {**fixture.fixture_chunk_start(), "n_rows": start, "missing_score": start}

    # --- 分割取得で1行を渡す（README.md「テスト」）---
    def each(sql, handler, **kwargs):
        handler(fixture.FIXTURE_COLUMNS, [(1, "x", None)])

    monkeypatch.setattr(odbc_stages, "fixture_chunk_start", seeded)
    monkeypatch.setattr(odbc_stages, "odbc_each_chunk", each)
    count = start + 1
    result = odbc_stages.odbc_stage_chunk("SELECT ...", [], 1, count)
    assert (result["status"], result["detail"]) == ("PASS", f"rows={count}")
    columns, rows = result["value"]["table"]
    assert rows == [(count, count, None, None)]
    path = tmp_path / "chunk.csv"
    odbc_output.contract_write_csv(path, columns, rows)
    assert path.read_text(encoding="utf-8-sig").splitlines()[1] == f"{count},{count},,"
    assert odbc_stages.odbc_stage_chunk("SELECT ...", [], 1, start)["status"] == "FAIL"


# --- score の合計が 32 ビット整数を超えたら決まった文で止め、範囲内なら整数で返す（R と同じ）（README.md「テスト」）---
def test_summary_total_outside_int32_stops() -> None:
    over = [{"category": "x", "score": 2147483647}, {"category": "x", "score": 1}]
    with pytest.raises(ValueError, match="score の合計が 32 ビット整数の範囲外です。"):
        fixture.fixture_summary(over)
    inside = [*over, {"category": "x", "score": -1}]
    assert fixture.fixture_summary(inside) == [("x", 3, 2147483647)]


# --- 接続の失敗は、生のメッセージを出さずに分類する（README.md「テスト」）---
def test_classify_error_hides_raw_message() -> None:
    assert "証明書" in checks.odbc_classify_error("SSL Provider: certificate verify failed")
    assert "認証" in checks.odbc_classify_error("Login failed for user 'sa'")
    assert "接続先" in checks.odbc_classify_error("TCP Provider: timeout")


# --- SQL Server から取得した表の CSV を見本と照合する（README.md「テスト」）---
def check_live_csv_matches_sample(name: str, tmp_path: Path) -> None:
    dest = tmp_path / f"{name}.csv"
    sql = odbc.contract_path("tests", f"extract-{name}.sql").read_text(encoding="utf-8")
    odbc_output.contract_write_csv(dest, *odbc.odbc_query(sql))
    assert dest.read_bytes() == odbc.contract_path("tests", f"{name}.csv").read_bytes()


# --- 実接続で接続用データの CSV を見本と照合する（README.md「テスト」）---
@pytest.mark.skipif(
    os.environ.get("LAB_SQL_INTEGRATION") != "1", reason="実接続は明示的に有効にする"
)
def test_live_fixture_csv_matches_contract_golden(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    assert checks.odbc_check(write=False)
    assert "SQL SERVER ODBC OK" in capsys.readouterr().out.splitlines()
    check_live_csv_matches_sample("fixture", tmp_path)


# --- 実接続で型の検査と型見本の CSV を確かめる（README.md「テスト」）---
@pytest.mark.skipif(
    os.environ.get("LAB_SQL_INTEGRATION") != "1", reason="実接続は明示的に有効にする"
)
def test_live_type_fixture_csv_matches_contract_golden(tmp_path: Path) -> None:
    if os.environ.get("LAB_EXPECT_READONLY") == "1":
        sql = (
            "SELECT COALESCE(HAS_PERMS_BY_NAME('dbo.type_fixture', 'OBJECT', 'SELECT'), 0)"
            " AS can_select"
        )
        columns, access = odbc.odbc_query(sql)
        assert columns == ["can_select"]
        if access == [(0,)]:
            pytest.skip("dbo.type_fixture の SELECT 権限が無い")
        assert access == [(1,)]
    assert checks.odbc_check_types(write=False)
    check_live_csv_matches_sample("types", tmp_path)


# --- 接続文字列に足す設定は「キー=値;…」で読み、Trusted_Connection=yes ならパスワードを求めない（README.md「テスト」）---
def test_extra_connection_settings_and_trusted_auth(monkeypatch: pytest.MonkeyPatch) -> None:
    assert odbc.odbc_extra("") == {}
    assert odbc.odbc_extra(" Trusted_Connection = yes ; ServerSPN=MSSQLSvc/db:1433;") == {
        "Trusted_Connection": "yes",
        "ServerSPN": "MSSQLSvc/db:1433",
    }
    with pytest.raises(ValueError, match="キー=値"):
        odbc.odbc_extra("novalue")
    assert odbc.odbc_trusted({"trusted_connection": "YES"})
    assert not odbc.odbc_trusted({"Encrypt": "yes"})
    seen = {}
    fake = SimpleNamespace(connect=lambda text, **kwargs: seen.setdefault("text", text))
    monkeypatch.setattr(odbc, "pyodbc", fake)
    monkeypatch.delenv("LAB_SQL_PASSWORD", raising=False)
    monkeypatch.setenv("LAB_ODBC_EXTRA", "\u3000Trusted_Connection\u00a0=\u00a0yes\u3000;App=A B")
    odbc.odbc_connect()
    assert "Trusted_Connection={yes}" in seen["text"]
    assert "App={A B}" in seen["text"]
    assert "PWD=" not in seen["text"] and "UID=" not in seen["text"]


# --- 型と値の検査を項目別の判定で確かめる（../contract/tests/types.json）---
def test_type_checks_are_itemised() -> None:
    columns, rows = golden_types()
    table = checks.odbc_type_checks(columns, [tuple(row) for row in rows])
    assert [row[0] for row in table[:4]] == ["columns", "rows", "id:type", "label:type"]
    assert all(row[1] == "PASS" for row in table)
    bad = [tuple(row[:7]) + (float(row[7]) if row[7] is not None else None,) for row in rows]
    assert [row[0] for row in checks.odbc_type_checks(columns, bad) if row[1] == "FAIL"] == [
        "big:type",
        "big:exact",
    ]


# --- 空の結果を含め、列名・型・値に基づく判定を確かめる（README.md「テスト」）---
def test_fixture_types_and_values_use_metadata_and_column_names(monkeypatch):
    columns, rows = golden_types()
    types = {name: type(value) for name, value in zip(columns, rows[0], strict=True)}

    # --- 型の検査結果を項目名で引けるようにする（README.md「テスト」）---
    def status(names, values):
        table = checks.odbc_type_checks(names, values, types)
        return {item: state for item, state, _ in table}

    for size in range(3):
        short = status(columns, rows[:size])
        assert (short["label:type"], short["rows"], short["nulls"]) == ("PASS", "FAIL", "FAIL")
    rows[0][1] = None
    cursor = MagicMock()
    cursor.description = list(types.items())
    received_rows = rows
    cursor.__iter__.side_effect = lambda: iter(received_rows)
    connection = Mock()
    connection.cursor.return_value = cursor
    monkeypatch.setattr(odbc, "odbc_connect", Mock(return_value=connection))
    assert checks.odbc_check_types(write=False)
    assert odbc_stages.odbc_stage_types()["status"] == "PASS"
    assert cursor.execute.call_count == 2
    cursor.execute.assert_called_with(checks.ODBC_TYPES_SQL)
    received_rows = []
    stage = odbc_stages.odbc_stage_types()
    empty = {name: state for name, state, _ in stage["value"]}
    assert (empty["label:type"], empty["rows"], empty["nulls"]) == ("PASS", "FAIL", "FAIL")
    types["label"] = int
    assert status(columns, rows)["label:type"] == "FAIL"
    types["label"] = str
    reordered = status(columns[::-1], [row[::-1] for row in rows])
    assert [name for name, state in reordered.items() if state == "FAIL"] == ["columns"]
    renamed = [f"{name}_backup" if name in {"label", "amount", "big"} else name for name in columns]
    values = status(renamed, rows)
    value_checks = ("big:exact", "nulls", "label:quote", "amount:value")
    assert all(values[key] == "FAIL" for key in value_checks)
    assert status(columns[:1] + columns[2:], [r[:1] + r[2:] for r in rows])["label:quote"] == "FAIL"
    rows[0][2] = Decimal("12.500000001")
    rows[0][7] = str(rows[0][7])
    rows[2][5] = date(2026, 1, 1)
    changed = status(columns, rows)
    assert [changed[key] for key in ("amount:value", "big:exact", "nulls")] == ["FAIL"] * 3


# --- 型の取得が止まれば、問い合わせの失敗を一度だけ記録する（README.md「テスト」）---
def test_type_query_errors_are_reported_once(monkeypatch, checks_dir, read_csv):
    cursor = Mock()
    cursor.execute.side_effect = RuntimeError("SQL Server 229")
    connection = Mock()
    connection.cursor.return_value = cursor
    monkeypatch.setattr(odbc, "odbc_connect", Mock(return_value=connection))
    with pytest.raises(RuntimeError, match="SQL Server 229"):
        checks.odbc_check_types()
    cursor.execute.assert_called_once_with(checks.ODBC_TYPES_SQL)
    (written,) = checks_dir.glob("*_types-check.csv")
    assert [(row["check"], row["status"]) for row in read_csv(written)] == [("query", "FAIL")]
    cursor.execute.reset_mock()
    with pytest.raises(RuntimeError, match="SQL Server 229"):
        odbc_stages.odbc_stage_types()
    cursor.execute.assert_called_once_with(checks.ODBC_TYPES_SQL)


# --- 権限の検査は権限ごとの表になり、形が違えば 1 行の FAIL（README.md「テスト」）---
def test_permission_checks_are_itemised() -> None:
    columns = ["can_read", "can_insert", "can_update", "can_delete", "can_alter", "can_control"]
    table = checks.odbc_permission_checks(columns, [(1, 1, 0, 0, 0, 0)])
    assert [row[0] for row in table] == ["SELECT", "INSERT", "UPDATE", "DELETE", "ALTER", "CONTROL"]
    assert [row[1] for row in table[:2]] == ["PASS", "FAIL"]
    assert table[1][2] == "allowed=1 expected=0"
    assert checks.odbc_permission_checks(["other"], [(1,)]) == [
        ("permissions", "FAIL", "対象表の権限を確認できません")
    ]


# --- 権限の応答が不正なら permissions の失敗を1件記録する（README.md「テスト」）---
@pytest.mark.parametrize("bad", [float("nan"), "unknown"])
def test_readonly_check_records_invalid_permission_response(monkeypatch, checks_dir, bad):
    columns = ["can_read", "can_insert", "can_update", "can_delete", "can_alter", "can_control"]
    monkeypatch.setattr(checks, "odbc_query", lambda *a, **kw: (columns, [(1, 0, 0, bad, 0, 0)]))
    with pytest.raises(RuntimeError, match="^対象表の読み取り専用権限を確認できません。$"):
        checks.odbc_readonly_check()
    (written,) = checks_dir.glob("*_readonly-check.csv")
    assert written.read_text(encoding="utf-8-sig").splitlines()[1:] == [
        '"permissions","FAIL","対象表の権限を確認できません"'
    ]


# --- 検査は既定で、成否によらず結果を CSV に書き、繋がらないときの元のエラーは残す（README.md「テスト」）---
def test_checks_write_csv_and_keep_connection_errors(
    monkeypatch: pytest.MonkeyPatch, checks_dir: Path
) -> None:
    results = checks_dir.parent / "lab-results.csv"
    monkeypatch.setattr(checks, "odbc_query", lambda sql, database=None, **kw: (["ok"], [(1,)]))
    assert checks.odbc_check()
    (written,) = checks_dir.glob("*_check.csv")
    assert written.read_text(encoding="utf-8-sig").splitlines() == [
        '"check","status","detail"',
        '"select_1","PASS",""',
    ]
    written.unlink()

    # --- ログインに失敗する問い合わせの代わり（README.md「テスト」）---
    def refuse(*args: Any, **kwargs: Any) -> None:
        raise RuntimeError("Login failed for user 'x'")

    monkeypatch.setattr(checks, "odbc_query", refuse)
    with pytest.raises(RuntimeError, match="Login failed"):
        checks.odbc_check()
    (failed,) = checks_dir.glob("*_check.csv")
    lines = failed.read_text(encoding="utf-8-sig").splitlines()
    assert lines[1] == '"query","FAIL","認証情報または利用者権限を確認"'
    columns = ["can_read", "can_insert", "can_update", "can_delete", "can_alter", "can_control"]
    monkeypatch.setattr(checks, "odbc_query", lambda sql, **kw: (columns, [(1, 1, 1, 1, 1, 1)]))
    with pytest.raises(RuntimeError, match="読み取り専用権限"):
        checks.odbc_readonly_check()
    assert len(list(checks_dir.glob("*_readonly-check.csv"))) == 1
    summary = results.read_text(encoding="utf-8-sig").splitlines()
    assert [line.split(",")[1] for line in summary[1:]] == [
        '"check"',
        '"check"',
        '"readonly-check"',
    ]
    assert [line.split(",")[2] for line in summary[1:]] == ['"PASS"', '"FAIL"', '"FAIL"']
    assert '"INSERT・UPDATE・DELETE・ALTER・CONTROL"' in summary[3]


# --- 検査の入口が失敗理由を出して終了コード1を返すか確かめる（README.md「テスト」）---
def test_main_prints_error_line_like_rscript(
    monkeypatch: pytest.MonkeyPatch, checks_dir: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.delenv("LAB_SQL_PASSWORD", raising=False)
    monkeypatch.delenv("LAB_ODBC_EXTRA", raising=False)
    assert check.main(["--check"]) == 1
    err = capsys.readouterr().err
    assert "Error: LAB_SQL_PASSWORD を設定してください。" in err
    assert "Traceback" not in err
    (written,) = checks_dir.glob("*_check.csv")
    assert written.read_text(encoding="utf-8-sig").splitlines()[1].startswith('"query","FAIL"')

    process = subprocess.run(
        [sys.executable, "tools/check.py", "--check"], cwd=ROOT, capture_output=True, text=True
    )
    assert process.returncode == 1
    assert "Error: LAB_SQL_PASSWORD を設定してください。" in process.stderr.splitlines()
    assert "Traceback" not in process.stderr


# --- SQL Server の版と種類は、取れればその値、形が違えば空（README.md「テスト」）---
def test_server_version_is_read_or_empty(monkeypatch: pytest.MonkeyPatch) -> None:
    rows = (["version", "edition"], [("16.0.4235.2", "Developer Edition (64-bit)")])
    monkeypatch.setattr(odbc, "odbc_query", lambda sql, database=None, **kw: rows)
    assert odbc.odbc_server_version() == {
        "sql_server_version": "16.0.4235.2",
        "sql_server_edition": "Developer Edition (64-bit)",
    }
    monkeypatch.setattr(odbc, "odbc_query", Mock(return_value=(["other"], [(1,)])))
    assert odbc.odbc_server_version()["sql_server_version"] == ""
    odbc.odbc_query.assert_called_once()

    # --- 繋がらない問い合わせの代わり（README.md「テスト」）---
    def down(*args: Any, **kwargs: Any) -> None:
        raise RuntimeError("down")

    monkeypatch.setattr(odbc, "odbc_query", Mock(side_effect=down))
    assert odbc.odbc_server_version()["sql_server_edition"] == ""
    odbc.odbc_query.assert_called_once()


# --- 結果の時刻は TZ の時刻帯で付ける（系の時刻帯の設定に頼らない）（../contract/runtime.yaml）---
def test_result_times_follow_tz(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TZ", "Asia/Tokyo")
    assert odbc_output.odbc_now("%z") == "+0900"
    monkeypatch.setenv("TZ", "UTC")
    assert odbc_output.odbc_now("%z") == "+0000"
    monkeypatch.delenv("TZ")
    assert odbc_output.odbc_now("%z") == "+0900"
    monkeypatch.setenv("TZ", "Not/AZone")
    assert re.fullmatch(r"\d{4}-\d{2}-\d{2} [0-9:]{8}", odbc_output.odbc_now("%Y-%m-%d %H:%M:%S"))


# --- 診断は段ごとに PASS/FAIL/SKIP を出し、既定で CSV に書く（パスワードの値と接続先は出さない）（README.md「テスト」）---
def test_diagnose_skips_later_stages_and_writes_csv(
    read_csv, monkeypatch: pytest.MonkeyPatch, checks_dir: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("LAB_SQL_SERVER", "secret-host")
    for name in ("LAB_SQL_PASSWORD", "LAB_ODBC_EXTRA"):
        monkeypatch.delenv(name, raising=False)
    drivers = Mock(return_value=[])
    monkeypatch.setattr(odbc, "pyodbc", SimpleNamespace(drivers=drivers))
    rows = checks.odbc_diagnose()
    drivers.assert_called_once_with()
    output = capsys.readouterr().out.splitlines()
    assert output[0] == "stage,status,detail"
    assert [row[0] for row in rows] == [
        "credentials",
        "packages",
        "driver",
        "network",
        "connection",
    ]
    assert [rows[i][1] for i in (0, 3, 4)] == ["FAIL", "SKIP", "SKIP"]
    assert not any("secret-host" in line for line in output)
    (written,) = checks_dir.glob("*_diagnose.csv")
    assert [row["check"] for row in read_csv(written)] == [row[0] for row in rows]


# --- 範囲外のポートを SKIP とし、診断を続ける（README.md「テスト」）---
def test_diagnose_skips_out_of_range_ports(monkeypatch):
    for name in ("LAB_SQL_PASSWORD", "LAB_ODBC_EXTRA"):
        monkeypatch.delenv(name, raising=False)
    connect = MagicMock()
    monkeypatch.setattr(checks.socket, "create_connection", connect)
    for port in ("9" * 5000, "65536", "0", "00080"):
        monkeypatch.setenv("LAB_SQL_SERVER", "tcp:db," + port)
        rows = checks.odbc_diagnose(write=False)
        assert rows[3][:2] == ("network", "PASS" if port == "00080" else "SKIP")
    connect.assert_called_once_with(("db", 80), timeout=2)


# --- 名前として読めない接続先でも、診断は network を FAIL にして続け、CSV を書く（R と同じ）（README.md「テスト」）---
def test_diagnose_marks_unreadable_host_as_network_fail(
    monkeypatch: pytest.MonkeyPatch, checks_dir: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("LAB_SQL_SERVER", "tcp:a..b,1433")
    for name in ("LAB_SQL_PASSWORD", "LAB_ODBC_EXTRA"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setattr(odbc, "pyodbc", SimpleNamespace(drivers=Mock(return_value=[])))
    rows = checks.odbc_diagnose()
    assert [row[1] for row in rows[3:5]] == ["FAIL", "SKIP"]
    assert rows[3][2] == "接続先・ポートを確認"
    assert "a..b" not in capsys.readouterr().out
    assert len(list(checks_dir.glob("*_diagnose.csv"))) == 1


# --- 分割集計のスコアに通常集計と同じ整数書式と範囲を使う（README.md「テスト」）---
def test_chunk_uses_summary_integer_format_and_range():
    # --- 指定したスコアを分割集計に足す（README.md「テスト」）---
    def add(state, scores):
        rows = [(i, "x", score) for i, score in enumerate(scores)]
        return fixture.fixture_chunk_add(state, fixture.FIXTURE_COLUMNS, rows)

    start = add(fixture.fixture_chunk_start(), [" +10 ", None, "-2"])
    assert fixture.fixture_chunk_table(start)[1] == [(3, 1, -2, 10)]
    missing = add(start, [float("nan"), None])
    assert fixture.fixture_chunk_table(missing)[1] == [(5, 3, -2, 10)]
    bounds = add(start, [-2147483647, 2147483647])
    assert fixture.fixture_chunk_table(bounds)[1] == [(5, 1, -2147483647, 2147483647)]
    for bad in ([1.8, 2.4], ["1.8"], [2147483648], [True], ["x", ""], [Decimal("NaN")]):
        with pytest.raises(ValueError) as full:
            fixture.fixture_summary({"category": "x", "score": score} for score in bad)
        with pytest.raises(ValueError) as chunk:
            add(start, bad)
        assert chunk.value.args == full.value.args
        assert fixture.fixture_chunk_table(start)[1] == [(3, 1, -2, 10)]


# --- 分割取得の件数を整数値と照合し、真偽値と小数を退ける（README.md「テスト」）---
def test_stage_chunk_accepts_integral_counts_and_excludes_bool(monkeypatch):
    # --- 分割取得で1行を渡す（README.md「テスト」）---
    def each(sql, handler, **kwargs):
        handler(fixture.FIXTURE_COLUMNS, [(1, "x", 1)])

    monkeypatch.setattr(odbc_stages, "odbc_each_chunk", each)
    for count in (1, 1.0):
        assert odbc_stages.odbc_stage_chunk("SELECT ...", [], 1, count)["status"] == "PASS"
    for count in (True, 1.5, None, -1, "1"):
        assert odbc_stages.odbc_stage_chunk("SELECT ...", [], 1, count)["status"] == "FAIL"


# --- 分けて読む集計は、部分の分け方によらず同じになり、列が違えば止める（README.md「テスト」）---
def test_chunk_summary_is_independent_of_chunking(tmp_path: Path) -> None:
    columns = ["fixture_id", "category", "score"]
    rows = [(1, "alpha", 3), (2, "beta", None), (3, "alpha", 4), (4, "beta", 8)]
    whole = fixture.fixture_chunk_add(fixture.fixture_chunk_start(), columns, rows)
    parts = fixture.fixture_chunk_start()
    for chunk in (rows[:2], rows[2:]):
        parts = fixture.fixture_chunk_add(parts, columns, chunk)
    assert fixture.fixture_chunk_table(parts) == fixture.fixture_chunk_table(whole)
    assert fixture.fixture_chunk_table(whole) == (
        ["n_rows", "missing_score", "min_score", "max_score"],
        [(4, 1, 3, 8)],
    )
    with pytest.raises(ValueError, match="列が一致しません"):
        fixture.fixture_chunk_add(parts, ["fixture_id", "score"], rows)
    path = odbc_output.contract_write_csv(
        tmp_path / "chunk.csv", *fixture.fixture_chunk_table(fixture.fixture_chunk_start())
    )
    assert path.read_text(encoding="utf-8-sig").splitlines() == [
        '"n_rows","missing_score","min_score","max_score"',
        "0,0,,",
    ]


# --- 接続前のエラーと記録に残す認証・キー名を共通の見本で確かめる（README.md「テスト」）---
def test_extra_settings_match_contract(monkeypatch: pytest.MonkeyPatch) -> None:
    cases = json.loads(
        odbc.contract_path("tests", "odbc-extra-cases.json").read_text(encoding="utf-8")
    )
    connect = Mock()
    monkeypatch.setattr(odbc, "pyodbc", SimpleNamespace(connect=connect))
    for case in cases["cases"]:
        monkeypatch.setenv("LAB_ODBC_EXTRA", case["input"])
        if "error" in case:
            with pytest.raises(ValueError) as caught:
                odbc.odbc_connect()
            assert str(caught.value) == case["error"]
        else:
            assert odbc.odbc_trusted() == (case["auth"] == "trusted")
        ledger = odbc_verify.odbc_site_ledger()
        assert (ledger["auth"], ledger["extra_keys"]) == (
            case.get("auth", "unknown"),
            case.get("keys", ""),
        )
    connect.assert_not_called()


# --- 両方のコンテナの文字 CSV・結果一覧・SHA-256 を同じ見本と照合する（README.md「テスト」）---
def test_text_output_and_hash_match_contract(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import lab_common

    spec = json.loads(
        odbc.contract_path("tests", "lab-output-cases.json").read_text(encoding="utf-8")
    )
    columns = [spec["column"]]
    rows = [[value] for value in spec["values"]]
    path = tmp_path / "文字.csv"
    for data, expected in (([], spec["header"]), (rows, spec["header"] + spec["data"])):
        lab_common.lab_write_csv(columns, data, path)
        assert path.read_bytes() == expected.encode("utf-8-sig")
        odbc_output.contract_write_csv(path, columns, data)
        assert path.read_bytes() == expected.encode("utf-8-sig")
    assert lab_common.lab_sha256(path) == odbc_verify.odbc_file_sha256(path) == spec["sha256"]
    absent = tmp_path / "missing"
    with pytest.raises(FileNotFoundError):
        lab_common.lab_sha256(absent)
    assert odbc_verify.odbc_file_sha256(absent) == ""

    moment = datetime(2026, 1, 2, tzinfo=ZoneInfo("UTC"))
    clock = Mock()
    clock.now.side_effect = moment.astimezone
    monkeypatch.setenv("TZ", "Asia/Tokyo")
    monkeypatch.setenv("LAB_CONTRACT_DIR", str(ROOT.parent / "contract"))
    monkeypatch.setattr(lab_common, "datetime", clock)
    monkeypatch.setattr(odbc_output, "datetime", clock)
    for append in (lab_common.lab_append_result, odbc_output.odbc_append_result):
        ledger = tmp_path / f"{append.__name__}.csv"
        monkeypatch.setenv("LAB_RESULTS_FILE", str(ledger))
        expected = spec["results_header"]
        for entry in spec["results"]:
            append(**entry["input"])
            expected += entry["row"]
            assert ledger.read_bytes() == expected.encode("utf-8-sig")


# --- 結果の一覧に足すとき、項目と判定の数が違えば、何も書かずに止める（R と同じく止める）（README.md「テスト」）---
def test_append_result_stops_when_items_and_statuses_differ(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    ledger = tmp_path / "results" / "lab-results.csv"
    monkeypatch.setenv("LAB_RESULTS_FILE", str(ledger))
    with pytest.raises(ValueError, match="^items と statuses の長さが違います。$"):
        odbc_output.odbc_append_result("k", ["FAIL", "PASS"], ["a", "b", "c"], "f.csv")
    with pytest.raises(ValueError, match="^items と statuses の長さが違います。$"):
        odbc_output.odbc_append_result("k", ["PASS", "FAIL"], ["a"], "f.csv")
    assert not ledger.parent.exists()


# --- FAIL がない場合は判定の欠損を成功として台帳に追記しない（README.md「テスト」）---
def test_append_result_missing_status(read_csv, monkeypatch, tmp_path: Path) -> None:
    ledger = tmp_path / "ledger.csv"
    monkeypatch.setenv("LAB_RESULTS_FILE", str(ledger))
    odbc_output.odbc_append_result("k", ["OTHER"], ["a"], "f.csv")
    saved = ledger.read_bytes()
    for statuses in ([None], ["WARN", None]):
        with pytest.raises(ValueError):
            odbc_output.odbc_append_result("k", statuses, ["a"] * len(statuses), "f.csv")
        assert ledger.read_bytes() == saved
    odbc_output.odbc_append_result("k", ["FAIL", None], ["a", "b"], "f.csv")
    assert [row["result"] for row in read_csv(ledger)] == ["PASS", "FAIL"]


# --- 検査の表に status 列が無ければ、結果の一覧に書かずに止める（R と同じく止める）（README.md「テスト」）---
def test_write_check_stops_without_status_column(checks_dir: Path) -> None:
    with pytest.raises(ValueError, match="^status 列がありません。$"):
        odbc_output.odbc_write_check("x", [("a", "FAIL")], columns=["check", "result"])
    (written,) = checks_dir.glob("*_x.csv")
    assert written.read_text(encoding="utf-8-sig").splitlines()[-1] == '"a","FAIL"'
    assert not (checks_dir.parent / "lab-results.csv").exists()


# --- check 列が無い検査は詳細だけを書き、一覧への記録前に止まる（README.md「テスト」）---
@pytest.mark.parametrize(
    "columns,rows", [(["status"], []), (["status", "check_id"], [("FAIL", "a")])]
)
def test_write_check_requires_exact_check_column(checks_dir: Path, columns, rows) -> None:
    with pytest.raises(ValueError, match="check"):
        odbc_output.odbc_write_check("x", rows, columns)
    (written,) = checks_dir.glob("*_x.csv")
    assert written.read_text(encoding="utf-8-sig").splitlines()[0] == ",".join(
        f'"{name}"' for name in columns
    )
    assert not (checks_dir.parent / "lab-results.csv").exists()


# --- 検査結果のパスにある余分なドットと区切りを除く（README.md「テスト」）---
def test_write_check_normalizes_relative_directory(tmp_path, monkeypatch, read_csv, capsys) -> None:
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("LAB_CHECKS_DIR", "./checks//./")
    monkeypatch.setenv("LAB_RESULTS_FILE", "ledger.csv")
    path = odbc_output.odbc_write_check("x", [odbc_output.odbc_check_row("a", "PASS")])
    assert str(path) == f"checks/{path.name}" and path.exists()
    assert capsys.readouterr().err.strip() == f"[odbc] 結果: {path}"
    assert read_csv(Path("ledger.csv"))[0]["file"] == str(path)


# --- 項目名を渡せば、status だけの検査表も結果一覧に記録できる（README.md「テスト」）---
def test_write_check_uses_explicit_items(checks_dir: Path, read_csv) -> None:
    row = {"status": "FAIL"}
    path = odbc_output.odbc_write_check("x", [tuple(row.values())], columns=row.keys(), items=["a"])
    assert read_csv(path) == [{"status": "FAIL"}]
    (result,) = read_csv(checks_dir.parent / "lab-results.csv")
    assert (result["result"], result["failed"]) == ("FAIL", "a")
    row = {"status": "WARN", "check": "b"}
    path = odbc_output.odbc_write_check("y", [tuple(row.values())], columns=row.keys())
    assert read_csv(path) == [row]
    result = read_csv(checks_dir.parent / "lab-results.csv")[-1]
    assert (result["result"], result["failed"]) == ("WARN", "b")
