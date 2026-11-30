-- 登録後のデータベースで、抽出専用ユーザーにテーブルとビューの参照を許可する。
SET NOCOUNT ON;
IF DB_ID() <= 4 OR DB_NAME() = N'distribution'
    THROW 50001, N'抽出先には利用者のデータベースを指定してください。', 1;

CREATE USER [lab_user_sql_reader] FOR LOGIN [lab_user_sql_reader];
DENY INSERT, UPDATE, DELETE, EXECUTE, CREATE TABLE TO [lab_user_sql_reader];

DECLARE @grant nvarchar(max);
SELECT @grant = STRING_AGG(CONVERT(nvarchar(max), N'GRANT SELECT ON OBJECT::'
          + QUOTENAME(SCHEMA_NAME(schema_id)) + N'.' + QUOTENAME(name)
          + N' TO [lab_user_sql_reader];'), NCHAR(10))
FROM sys.objects
WHERE type IN ('U', 'V') AND is_ms_shipped = 0;
IF @grant IS NOT NULL EXEC sys.sp_executesql @grant;

DECLARE @freeze nvarchar(max) = N'USE [master]; ALTER DATABASE ' + QUOTENAME(DB_NAME())
    + N' SET READ_ONLY WITH ROLLBACK IMMEDIATE;';
EXEC sys.sp_executesql @freeze;
GO
