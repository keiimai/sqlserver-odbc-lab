#!/bin/sh
# --- 見本データのテーブルを作り直して登録する（README.md）---
set -eu
SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" /opt/mssql-tools18/bin/sqlcmd \
    -S localhost -U sa -C -b -f 65001 -i /lab/sql/setup-fixture.sql
printf '%s\n' 'SQL SERVER FIXTURE LOADED'
