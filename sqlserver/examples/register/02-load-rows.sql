-- 検査に使うテーブルと2行のデータを用意する。
SET XACT_ABORT ON;
BEGIN TRANSACTION;

IF OBJECT_ID(N'dbo.UserSqlCheckSample', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.UserSqlCheckSample (
        sample_id int NOT NULL PRIMARY KEY,
        score int NOT NULL
    );

    INSERT INTO dbo.UserSqlCheckSample (sample_id, score)
    VALUES (1, 123), (2, 321);
END;

COMMIT TRANSACTION;
GO
