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

    IF SCHEMA_ID(N'ops') IS NULL
        EXEC(N'CREATE SCHEMA ops AUTHORIZATION dbo;');

    IF OBJECT_ID(N'ops.SchemaMigration', N'U') IS NULL
        CREATE TABLE ops.SchemaMigration (
            MigrationID NVARCHAR(100) NOT NULL CONSTRAINT PK_SchemaMigration PRIMARY KEY,
            AppliedAtUTC DATETIME2(3) NOT NULL CONSTRAINT DF_SchemaMigration_AppliedAtUTC DEFAULT SYSUTCDATETIME()
        );

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'001_TenantFoundation')
    BEGIN
        IF SCHEMA_ID(N'core') IS NULL
            EXEC(N'CREATE SCHEMA core AUTHORIZATION dbo;');

        CREATE TABLE core.BusinessGroup (
            BusinessGroupID BIGINT IDENTITY NOT NULL CONSTRAINT PK_BusinessGroup PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_BusinessGroup_PublicID DEFAULT NEWID(),
            DisplayName NVARCHAR(200) NOT NULL,
            CONSTRAINT UQ_BusinessGroup_PublicID UNIQUE (PublicID)
        );

        CREATE TABLE core.Organization (
            OrganizationID BIGINT IDENTITY NOT NULL CONSTRAINT PK_Organization PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_Organization_PublicID DEFAULT NEWID(),
            BusinessGroupID BIGINT NULL,
            DisplayName NVARCHAR(200) NOT NULL,
            CONSTRAINT UQ_Organization_PublicID UNIQUE (PublicID),
            CONSTRAINT FK_Organization_BusinessGroup FOREIGN KEY (BusinessGroupID)
                REFERENCES core.BusinessGroup (BusinessGroupID)
        );

        CREATE TABLE core.Branch (
            BranchID BIGINT IDENTITY NOT NULL CONSTRAINT PK_Branch PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_Branch_PublicID DEFAULT NEWID(),
            OrganizationID BIGINT NOT NULL,
            DisplayName NVARCHAR(200) NOT NULL,
            CONSTRAINT UQ_Branch_PublicID UNIQUE (PublicID),
            CONSTRAINT UQ_Branch_Organization_Branch UNIQUE (OrganizationID, BranchID),
            CONSTRAINT FK_Branch_Organization FOREIGN KEY (OrganizationID)
                REFERENCES core.Organization (OrganizationID)
        );

        CREATE TABLE core.Warehouse (
            WarehouseID BIGINT IDENTITY NOT NULL CONSTRAINT PK_Warehouse PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_Warehouse_PublicID DEFAULT NEWID(),
            OrganizationID BIGINT NOT NULL,
            BranchID BIGINT NOT NULL,
            DisplayName NVARCHAR(200) NOT NULL,
            CONSTRAINT UQ_Warehouse_PublicID UNIQUE (PublicID),
            CONSTRAINT UQ_Warehouse_Organization_Branch_Warehouse UNIQUE (OrganizationID, BranchID, WarehouseID),
            CONSTRAINT FK_Warehouse_Organization_Branch FOREIGN KEY (OrganizationID, BranchID)
                REFERENCES core.Branch (OrganizationID, BranchID)
        );

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'001_TenantFoundation');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
