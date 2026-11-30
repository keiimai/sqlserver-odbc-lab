# --- 分割取得と実接続での取得・型・権限のテスト（対：tests/testthat/test-odbc-direct.R、README.md「テスト」）---
from __future__ import annotations

import json
import os
from contextlib import closing
from unittest.mock import Mock

import pytest

import odbc
from fixture import fixture_summary
from odbc import contract_path, odbc_connect, odbc_each_chunk, odbc_query
from odbc_checks import odbc_readonly_check
from odbc_stages import odbc_stage_summary
from odbc_validation import odbc_validate, odbc_validation_failed


# --- 分割取得の入力（handler・batch_size・params）を確かめる（README.md「テスト」）---
def test_chunk_input_validation():
    with pytest.raises(ValueError, match="handler"):
        odbc_each_chunk("SELECT 1", None)
    for size in (0, -1, 1.5, None, True, float("inf"), float("nan"), 2147483648):
        with pytest.raises(ValueError, match="batch_size"):
            odbc_each_chunk("SELECT 1", lambda *_: None, batch_size=size)
    with pytest.raises(ValueError, match="params"):
        odbc_each_chunk("SELECT 1", lambda *_: None, params=1)


# --- 整数値の小数で指定した batch_size を整数として渡す（README.md「テスト」）---
def test_chunk_size_accepts_integral_float(monkeypatch):
    connection = Mock()
    cursor = connection.cursor.return_value
    cursor.description = [("x", int)]
    cursor.fetchmany.side_effect = [[(1,)], []]
    monkeypatch.setattr(odbc, "odbc_connect", lambda database: connection)
    assert odbc_query("SELECT 1 AS x", batch_size=1000.0) == (["x"], [(1,)])
    sizes = [call.args[0] for call in cursor.fetchmany.call_args_list]
    assert sizes == [1000, 1000] and all(type(size) is int for size in sizes)


# --- 取得は結果列のない SQL で止まり、列のある0行の SELECT を返す（README.md「テスト」）---
def test_query_rejects_no_result_set_but_returns_empty_select(monkeypatch):
    connection = Mock()
    cursor = connection.cursor.return_value
    monkeypatch.setattr(odbc, "odbc_connect", lambda database: connection)
    cursor.description = None
    with pytest.raises(ValueError, match="^SQL は結果セットを返しません。$"):
        odbc_query("SET NOCOUNT ON")
    cursor.fetchmany.assert_not_called()
    connection.close.assert_called_once()
    cursor.description = [("x", int)]
    cursor.fetchmany.return_value = []
    assert odbc_query("SELECT 1 AS x WHERE 1=0") == (["x"], [])


# --- 実接続で条件ごとの取得行・型・分割の大きさを確かめる（README.md「テスト」）---
@pytest.mark.skipif(os.getenv("LAB_SQL_INTEGRATION") != "1", reason="実接続は明示的に有効にする")
def test_live_direct_and_chunked_query():
    with pytest.raises(ValueError, match="^SQL は結果セットを返しません。$"):
        odbc_query("SET NOCOUNT ON")
    columns, rows = odbc_query("SELECT 'x' AS category, CAST(3 AS bigint) AS score")
    assert fixture_summary(dict(zip(columns, row, strict=True)) for row in rows) == [("x", 1, 3)]
    spec = {"columns": [{"name": "score", "type": "integer", "min": 3.5}]}
    checked = odbc_validate(["score"], [(row[1],) for row in rows], spec, write=False)
    assert odbc_validation_failed(checked) == "score:min"
    columns, rows = odbc_query("SELECT 1 AS category, CAST(3 AS bigint) AS score WHERE 1=0")
    assert odbc_stage_summary(columns, rows)["value"] == []
    sql = contract_path("extract-fixture-filtered.sql").read_text(encoding="utf-8")
    cases = json.loads(
        contract_path("tests", "direct-query-cases.json").read_text(encoding="utf-8")
    )["cases"]
    for case in cases:
        columns, rows = odbc_query(sql, params=[case["minimum"]], batch_size=1)
        assert columns == ["fixture_id", "category", "score"]
        assert [row[0] for row in rows] == case["ids"]
        batches: list = []
        meta = odbc_each_chunk(
            sql,
            lambda cols, part, batches=batches: batches.append(part),
            params=[case["minimum"]],
            batch_size=1,
        )
        assert meta["n_rows"] == len(case["ids"])
        assert all(len(part) == 1 for part in batches)


# --- 実接続で利用者の権限と更新の拒否を確かめる（README.md「テスト」）---
@pytest.mark.skipif(os.getenv("LAB_SQL_INTEGRATION") != "1", reason="実接続は明示的に有効にする")
def test_live_connection_fixture_permissions():
    if os.getenv("LAB_EXPECT_READONLY") == "1":
        assert odbc_readonly_check(write=False)
        with closing(odbc_connect()) as connection, closing(connection.cursor()) as cursor:
            cursor.execute("SELECT fixture_id FROM dbo.connection_fixture WHERE fixture_id = 1")
            assert [tuple(row) for row in cursor.fetchall()] == [(1,)]
            with pytest.raises(Exception, match="229|permission|権限"):
                cursor.execute("UPDATE dbo.connection_fixture SET score = score WHERE 1 = 0")
    else:
        with pytest.raises(RuntimeError, match="読み取り専用"):
            odbc_readonly_check(write=False)
