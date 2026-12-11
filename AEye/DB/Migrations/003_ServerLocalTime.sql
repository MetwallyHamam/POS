SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'AEye'
   AND (DB_NAME() NOT LIKE N'AEye[_]InstallProbe[_]%'
        OR COALESCE(CONVERT(SYSNAME, SESSION_CONTEXT(N'AEye.InstallProbe')), N'') <> DB_NAME())
    THROW 50001, 'Run this migration against AEye or an explicitly enabled install probe.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @LockResult INT;
    EXEC @LockResult = sys.sp_getapplock
        @Resource = N'AEye.DatabaseMigrations',
        @LockMode = N'Exclusive',
        @LockOwner = N'Transaction',
        @LockTimeout = 10000;

    IF @LockResult < 0
        THROW 50002, 'Could not acquire the database migration lock.', 1;

    IF OBJECT_ID(N'ops.SchemaMigration', N'U') IS NULL
        THROW 50003, 'Apply migrations 001 and 002 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'002_ScopedAuthorization')
        THROW 50003, 'Apply migration 002 before migration 003.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'003_ServerLocalTime')
    BEGIN
        DECLARE @ServerTimeZone SYSNAME = CONVERT(SYSNAME, SESSION_CONTEXT(N'AEye.ServerTimeZone'));

        IF @ServerTimeZone IS NULL OR NOT EXISTS (
            SELECT 1 FROM sys.time_zone_info WHERE name = @ServerTimeZone
        )
            THROW 50004, 'Set AEye.ServerTimeZone to the SQL Server Windows time zone before migrating.', 1;

        ALTER TABLE ops.SchemaMigration ADD AppliedAtServer DATETIMEOFFSET(3) NULL;

        EXEC sys.sp_executesql
            N'UPDATE ops.SchemaMigration
              SET AppliedAtServer = (AppliedAtUTC AT TIME ZONE N''UTC'') AT TIME ZONE @Zone;',
            N'@Zone SYSNAME', @Zone = @ServerTimeZone;

        ALTER TABLE ops.SchemaMigration ALTER COLUMN AppliedAtServer DATETIMEOFFSET(3) NOT NULL;
        ALTER TABLE ops.SchemaMigration ADD CONSTRAINT DF_SchemaMigration_AppliedAtServer
            DEFAULT SYSDATETIMEOFFSET() FOR AppliedAtServer;
        ALTER TABLE ops.SchemaMigration DROP CONSTRAINT DF_SchemaMigration_AppliedAtUTC;
        ALTER TABLE ops.SchemaMigration DROP COLUMN AppliedAtUTC;

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'003_ServerLocalTime');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;


