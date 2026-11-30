-- 自作データを登録する（流すたびに同じ中身に戻る）。
-- connection_fixture: 集計の試験（期待値 → contract/fixture-summary.json、その CSV の見本 → contract/tests/fixture-summary.csv）
-- type_fixture: CSV の書き方の試験（同じ値 → contract/tests/types.json、切り出しの見本 → contract/tests/types.csv）
USE [master];
GO
IF DB_ID(N'OdbcLab') IS NULL
    CREATE DATABASE [OdbcLab];
GO
USE [OdbcLab];
GO
SET XACT_ABORT ON;
BEGIN TRANSACTION;
DROP TABLE IF EXISTS dbo.connection_fixture;
CREATE TABLE dbo.connection_fixture (
    fixture_id int NOT NULL PRIMARY KEY,
    category varchar(8) NOT NULL,
    score int NOT NULL
);
INSERT INTO dbo.connection_fixture (fixture_id, category, score)
VALUES (1, 'alpha', 3), (2, 'beta', 8), (3, 'alpha', 4);

DROP TABLE IF EXISTS dbo.type_fixture;
CREATE TABLE dbo.type_fixture (
    id int NOT NULL PRIMARY KEY,
    label nvarchar(50) NULL,
    amount decimal(10, 2) NULL,
    ratio float NULL,
    flag bit NULL,
    day date NULL,
    stamp datetime2(3) NULL,
    big bigint NULL
);
INSERT INTO dbo.type_fixture (id, label, amount, ratio, flag, day, stamp, big)
VALUES
    (1, N'alpha', 12.50, 0.1, 1, '2026-01-02', '2026-01-02T03:04:05', 9007199254740993),
    (2, N'カンマ,と"引用符"', -3.00, 1e-05, 0, '1999-12-31', '1999-12-31T23:59:59.123', -1),
    (3, N'改行' + NCHAR(10) + N'を含む', NULL, NULL, NULL, NULL, NULL, NULL),
    (4, N'', 0.00, 123456789.123, 1, '2000-02-29', '2000-02-29T00:00:00.5', 0),
    (5, NULL, 1234567.89, -2.5, 0, '1970-01-01', '1970-01-01T00:00:00', -9007199254740993);
COMMIT TRANSACTION;
GO
