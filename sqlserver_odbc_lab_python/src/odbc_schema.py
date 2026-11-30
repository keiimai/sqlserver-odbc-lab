# --- SQL Server と ODBC が返す列と型を確かめる（対：R/odbc-schema.R、../README.md「確認」）---
from __future__ import annotations

from collections.abc import Sequence
from contextlib import closing
from typing import Any

from odbc import odbc_connect, odbc_query

#: 型の確認の結果の列（R の odbc_describe() が返す data.frame の列と同じ）。
ODBC_SCHEMA_COLUMNS = ["ordinal", "name", "sql_type", "language_type", "nullable"]

#: sp_describe_first_result_set の結果に要る列。
ODBC_METADATA_COLUMNS = ("name", "system_type_name", "is_nullable", "is_hidden")


# --- ODBC と SQL Server の結果の型を列の順で返す（結果を返さない SQL は止める）（../README.md「確認」）---
def odbc_describe(
    sql: str,
    params: Sequence[Any] | None = None,
    database: str | None = None,
    metadata_sql: str | None = None,
    metadata_params: str | None = None,
) -> list[dict]:
    if params is not None and not isinstance(params, (list, tuple)):
        raise ValueError("params はリストにしてください。")
    if metadata_sql is None and not params:
        metadata_sql = sql
    with closing(odbc_connect(database)) as con, closing(con.cursor()) as cursor:
        cursor.execute(sql, *(params or ()))
        description = cursor.description
        if description is None:
            raise ValueError("SQL は結果セットを返しません。")
        result = [
            {
                "ordinal": index,
                "name": col[0],
                "sql_type": None,
                "language_type": f"{col[1].__module__}.{col[1].__qualname__}",
                "nullable": None,
            }
            for index, col in enumerate(description, 1)
        ]
    if metadata_sql is not None:
        declare = "SET NOCOUNT ON; DECLARE @stmt nvarchar(max) = CONVERT(nvarchar(max), ?)"
        describe = "EXEC sys.sp_describe_first_result_set @tsql = @stmt"
        args = [metadata_sql]
        if metadata_params is None:
            query = f"{declare}; {describe}"
        else:
            query = f"{declare}, @decl nvarchar(max) = CONVERT(nvarchar(max), ?); {describe}, @params = @decl"
            args.append(metadata_params)
        columns, rows = odbc_query(query, database=database, params=args)
        if not all(name in columns for name in ODBC_METADATA_COLUMNS):
            raise ValueError("SQL Server の型情報を取得できません。")
        meta = [dict(zip(columns, row, strict=True)) for row in rows]
        meta = [row for row in meta if not row["is_hidden"]]
        names = [row["name"] for row in result]
        if any(row["is_hidden"] is None for row in meta) or [row["name"] for row in meta] != names:
            raise ValueError("SQL Server の型情報と取得結果の列が一致しません。")
        for entry, row in zip(result, meta, strict=True):
            entry["sql_type"] = row["system_type_name"]
            nullable = row["is_nullable"]
            entry["nullable"] = bool(nullable) if nullable is not None else None
    return result
