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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'006_LocalSignIn')
        THROW 50003, 'Apply migration 006 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'007_OrganizationWorkspace')
    BEGIN
        EXEC(N'CREATE PROCEDURE sec.GetSessionOrganizationWorkspace
            @TokenHash BINARY(32),
            @OrganizationPublicID UNIQUEIDENTIFIER
        AS
        BEGIN
            SET NOCOUNT ON;

            DECLARE @UserAccountID BIGINT, @OrganizationID BIGINT;
            SELECT @UserAccountID = account.UserAccountID
            FROM sec.SignInSession AS session
            JOIN sec.UserAccount AS account ON account.UserAccountID = session.UserAccountID
            WHERE session.TokenHash = @TokenHash AND session.RevokedAtServer IS NULL
              AND session.ExpiresAtServer > SYSDATETIMEOFFSET() AND account.IsActive = 1;

            IF @UserAccountID IS NULL
            BEGIN
                SELECT 401 AS StatusCode, CAST(NULL AS NVARCHAR(MAX)) AS Workspace;
                RETURN;
            END;

            SELECT @OrganizationID = OrganizationID FROM core.Organization
                WHERE PublicID = @OrganizationPublicID;

            DECLARE @Scope TABLE (BranchID BIGINT NULL, WarehouseID BIGINT NULL);
            INSERT @Scope (BranchID, WarehouseID)
            SELECT DISTINCT BranchID, WarehouseID FROM sec.UserRoleScope
            WHERE UserAccountID = @UserAccountID AND OrganizationID = @OrganizationID;

            IF NOT EXISTS (SELECT 1 FROM @Scope)
            BEGIN
                SELECT 403 AS StatusCode, CAST(NULL AS NVARCHAR(MAX)) AS Workspace;
                RETURN;
            END;

            SELECT 200 AS StatusCode, (
                SELECT organization.PublicID AS id, organization.DisplayName AS name,
                    JSON_QUERY((
                        SELECT branch.PublicID AS id, branch.DisplayName AS name,
                            JSON_QUERY((
                                SELECT warehouse.PublicID AS id, warehouse.DisplayName AS name
                                FROM core.Warehouse AS warehouse
                                WHERE warehouse.OrganizationID = branch.OrganizationID
                                  AND warehouse.BranchID = branch.BranchID
                                  AND EXISTS (
                                    SELECT 1 FROM @Scope AS scope
                                    WHERE (scope.BranchID IS NULL OR scope.BranchID = branch.BranchID)
                                      AND (scope.WarehouseID IS NULL OR scope.WarehouseID = warehouse.WarehouseID)
                                  )
                                ORDER BY warehouse.DisplayName, warehouse.PublicID
                                FOR JSON PATH
                            )) AS warehouses
                        FROM core.Branch AS branch
                        WHERE branch.OrganizationID = organization.OrganizationID
                          AND EXISTS (
                            SELECT 1 FROM @Scope AS scope
                            WHERE scope.BranchID IS NULL OR scope.BranchID = branch.BranchID
                          )
                        ORDER BY branch.DisplayName, branch.PublicID
                        FOR JSON PATH
                    )) AS branches
                FROM core.Organization AS organization
                WHERE organization.OrganizationID = @OrganizationID
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            ) AS Workspace;
        END;');

        GRANT EXECUTE ON OBJECT::sec.GetSessionOrganizationWorkspace TO AEyeWebRuntime;

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'007_OrganizationWorkspace');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;






