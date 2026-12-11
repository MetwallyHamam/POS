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
        THROW 50003, 'Apply 001_TenantFoundation first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'002_ScopedAuthorization')
    BEGIN
        IF SCHEMA_ID(N'sec') IS NULL
            EXEC(N'CREATE SCHEMA sec AUTHORIZATION dbo;');

        CREATE TABLE sec.UserAccount (
            UserAccountID BIGINT IDENTITY CONSTRAINT PK_UserAccount PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_UserAccount_PublicID DEFAULT NEWID(),
            DisplayName NVARCHAR(200) NOT NULL,
            IsActive BIT NOT NULL CONSTRAINT DF_UserAccount_IsActive DEFAULT 1,
            CONSTRAINT UQ_UserAccount_PublicID UNIQUE (PublicID)
        );

        CREATE TABLE sec.AccessRole (
            AccessRoleID BIGINT IDENTITY CONSTRAINT PK_AccessRole PRIMARY KEY,
            OrganizationID BIGINT NOT NULL,
            RoleName NVARCHAR(100) NOT NULL,
            CONSTRAINT FK_AccessRole_Organization FOREIGN KEY (OrganizationID)
                REFERENCES core.Organization (OrganizationID),
            CONSTRAINT UQ_AccessRole_Organization_RoleName UNIQUE (OrganizationID, RoleName),
            CONSTRAINT UQ_AccessRole_Organization_AccessRole UNIQUE (OrganizationID, AccessRoleID)
        );

        CREATE TABLE sec.RolePermission (
            AccessRoleID BIGINT NOT NULL,
            PermissionCode VARCHAR(100) NOT NULL,
            CONSTRAINT PK_RolePermission PRIMARY KEY (AccessRoleID, PermissionCode),
            CONSTRAINT FK_RolePermission_AccessRole FOREIGN KEY (AccessRoleID)
                REFERENCES sec.AccessRole (AccessRoleID)
        );

        CREATE TABLE sec.UserRoleScope (
            UserRoleScopeID BIGINT IDENTITY CONSTRAINT PK_UserRoleScope PRIMARY KEY,
            UserAccountID BIGINT NOT NULL,
            OrganizationID BIGINT NOT NULL,
            AccessRoleID BIGINT NOT NULL,
            BranchID BIGINT NULL,
            WarehouseID BIGINT NULL,
            CONSTRAINT UQ_UserRoleScope UNIQUE (UserAccountID, OrganizationID, AccessRoleID, BranchID, WarehouseID),
            CONSTRAINT CK_UserRoleScope_WarehouseRequiresBranch CHECK (WarehouseID IS NULL OR BranchID IS NOT NULL),
            CONSTRAINT FK_UserRoleScope_UserAccount FOREIGN KEY (UserAccountID)
                REFERENCES sec.UserAccount (UserAccountID),
            CONSTRAINT FK_UserRoleScope_Organization_AccessRole FOREIGN KEY (OrganizationID, AccessRoleID)
                REFERENCES sec.AccessRole (OrganizationID, AccessRoleID),
            CONSTRAINT FK_UserRoleScope_Organization_Branch FOREIGN KEY (OrganizationID, BranchID)
                REFERENCES core.Branch (OrganizationID, BranchID),
            CONSTRAINT FK_UserRoleScope_Organization_Branch_Warehouse FOREIGN KEY (OrganizationID, BranchID, WarehouseID)
                REFERENCES core.Warehouse (OrganizationID, BranchID, WarehouseID)
        );

        EXEC(N'CREATE FUNCTION sec.HasPermission (
            @UserAccountID BIGINT,
            @PermissionCode VARCHAR(100),
            @OrganizationID BIGINT,
            @BranchID BIGINT,
            @WarehouseID BIGINT
        )
        RETURNS BIT
        AS
        BEGIN
            IF @WarehouseID IS NOT NULL AND @BranchID IS NULL
                RETURN 0;

            IF @BranchID IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM core.Branch
                WHERE OrganizationID = @OrganizationID AND BranchID = @BranchID
            )
                RETURN 0;

            IF @WarehouseID IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM core.Warehouse
                WHERE OrganizationID = @OrganizationID AND BranchID = @BranchID
                  AND WarehouseID = @WarehouseID
            )
                RETURN 0;

            IF EXISTS (
                SELECT 1
                FROM sec.UserRoleScope AS scope
                INNER JOIN sec.UserAccount AS account ON account.UserAccountID = scope.UserAccountID
                INNER JOIN sec.RolePermission AS permission ON permission.AccessRoleID = scope.AccessRoleID
                WHERE scope.UserAccountID = @UserAccountID AND account.IsActive = 1
                  AND scope.OrganizationID = @OrganizationID AND permission.PermissionCode = @PermissionCode
                  AND (scope.BranchID IS NULL OR scope.BranchID = @BranchID)
                  AND (scope.WarehouseID IS NULL OR scope.WarehouseID = @WarehouseID)
            )
                RETURN 1;

            RETURN 0;
        END;');

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'002_ScopedAuthorization');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;

