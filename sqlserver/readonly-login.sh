#!/bin/sh
# --- readonly-check 用の読み取り専用ユーザーを作る（README.md）---
set -eu
: "${LAB_SQL_READONLY_PASSWORD:?LAB_SQL_READONLY_PASSWORD を渡してください}"
SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" /opt/mssql-tools18/bin/sqlcmd \
    -S localhost -U sa -C -b -f 65001 -i /lab/sql/readonly-login.sql
printf '%s\n' 'SQL SERVER READONLY LOGIN READY'
