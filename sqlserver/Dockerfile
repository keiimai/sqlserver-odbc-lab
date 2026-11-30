# ローカルの ODBC 接続検証に使う SQL Server 2022 CU28（x86-64 だけ）。
ARG SQLSERVER_SHA256=4525e3efac9f3e241cb003bb2ff2a82818b502f37e12049d788b1a9fa7e13b7f
FROM mcr.microsoft.com/mssql/server:2022-CU28-ubuntu-22.04@sha256:${SQLSERVER_SHA256}

# 無償の開発・テスト用エディションを既定にする。
ENV MSSQL_PID=Developer

# 自作データの登録は、この 1 つの入口（コンテナの中の sqlcmd）だけで行う。
COPY --chmod=0755 load-fixture.sh /usr/local/bin/lab-load-fixture

# 読み取り専用の利用者を作る入口（readonly-check が使う。パスワードは環境変数で渡す）
COPY --chmod=0755 readonly-login.sh /usr/local/bin/lab-readonly-login
