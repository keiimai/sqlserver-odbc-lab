-- 検査に使うデータベースを用意する。
IF DB_ID(N'OdbcLab') IS NULL
    CREATE DATABASE [OdbcLab];
GO

USE [OdbcLab];
GO
