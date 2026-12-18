/*
    Runs against master. Creates the warehouse database.
    scripts/deploy.py drops and recreates it when called with --recreate.
*/
IF DB_ID(N'BankDW') IS NULL
    CREATE DATABASE BankDW;
GO
