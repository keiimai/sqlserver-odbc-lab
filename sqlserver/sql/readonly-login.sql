-- 読み取り専用の利用者を作る（あればパスワードを替える）。readonly-check が、ラボの SQL Server でこの利用者として検査する。
-- パスワードは環境変数 LAB_SQL_READONLY_PASSWORD（sqlcmd の変数として読む。tools/lab.* がその場で作り、表示も保存もしない）。
-- 許すのは dbo.connection_fixture の SELECT だけ（自作データを入れ直すと表が作り直されるので、そのつど許し直す）。
USE [master];
GO
IF SUSER_ID(N'lab_reader') IS NULL
    CREATE LOGIN [lab_reader] WITH PASSWORD = N'$(LAB_SQL_READONLY_PASSWORD)', DEFAULT_DATABASE = [OdbcLab], CHECK_POLICY = ON;
ELSE
    ALTER LOGIN [lab_reader] WITH PASSWORD = N'$(LAB_SQL_READONLY_PASSWORD)';
GO
USE [OdbcLab];
GO
IF USER_ID(N'lab_reader') IS NULL
    CREATE USER [lab_reader] FOR LOGIN [lab_reader];
GO
GRANT SELECT ON OBJECT::dbo.connection_fixture TO [lab_reader];
GO
