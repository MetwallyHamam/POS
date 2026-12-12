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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'008_RetailCatalog')
        THROW 50003, 'Apply migration 008 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'009_CatalogApi')
    BEGIN
        CREATE TABLE catalog.ItemCreateRequest (
            OrganizationID BIGINT NOT NULL,
            UserAccountID BIGINT NOT NULL,
            RequestID UNIQUEIDENTIFIER NOT NULL,
            RequestHash BINARY(32) NOT NULL,
            ItemPublicID UNIQUEIDENTIFIER NOT NULL,
            CONSTRAINT PK_CatalogItemCreateRequest PRIMARY KEY (OrganizationID, UserAccountID, RequestID)
        );

        EXEC(N'CREATE FUNCTION sec.CatalogSessionActor (@TokenHash BINARY(32))
        RETURNS BIGINT
        AS
        BEGIN
            RETURN (
                SELECT account.UserAccountID
                FROM sec.SignInSession AS session
                JOIN sec.UserAccount AS account ON account.UserAccountID = session.UserAccountID
                WHERE session.TokenHash = @TokenHash AND session.RevokedAtServer IS NULL
                  AND session.ExpiresAtServer > SYSDATETIMEOFFSET() AND account.IsActive = 1
            );
        END;');

        EXEC(N'ALTER PROCEDURE catalog.CreateItem
            @OrganizationID BIGINT, @BaseUnitID BIGINT, @SKU NVARCHAR(64),
            @NameAR NVARCHAR(200) = NULL, @NameEN NVARCHAR(200) = NULL, @TrackingMode VARCHAR(12) = ''None'',
            @ItemPublicID UNIQUEIDENTIFIER = NULL OUTPUT, @ReturnResult BIT = 1
        AS
        BEGIN
            SET NOCOUNT ON;
            SET XACT_ABORT ON;

            DECLARE @ItemID BIGINT, @OwnTransaction BIT = IIF(@@TRANCOUNT = 0, 1, 0);
            IF @OwnTransaction = 1 BEGIN TRANSACTION;
            BEGIN TRY
                INSERT catalog.Item (OrganizationID, BaseUnitID, SKU, NameAR, NameEN, TrackingMode)
                SELECT @OrganizationID, @BaseUnitID, TRIM(@SKU), @NameAR, @NameEN, @TrackingMode
                FROM catalog.Unit WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND UnitID = @BaseUnitID AND IsActive = 1;

                IF @@ROWCOUNT <> 1
                    THROW 50401, ''An active base unit in this organization is required.'', 1;

                SET @ItemID = CONVERT(BIGINT, SCOPE_IDENTITY());
                INSERT catalog.ItemUnit (OrganizationID, ItemID, UnitID, FactorToBase)
                VALUES (@OrganizationID, @ItemID, @BaseUnitID, 1);

                SELECT @ItemPublicID = PublicID FROM catalog.Item WHERE ItemID = @ItemID;
                IF @OwnTransaction = 1 COMMIT TRANSACTION;
            END TRY
            BEGIN CATCH
                IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;

            IF @ReturnResult = 1 SELECT @ItemID AS ItemID, @ItemPublicID AS PublicID;
        END;');

        EXEC(N'CREATE PROCEDURE catalog.CreateSessionItem
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @BaseUnitPublicID UNIQUEIDENTIFIER, @SKU NVARCHAR(64), @NameAR NVARCHAR(200),
            @NameEN NVARCHAR(200), @TrackingMode VARCHAR(12), @RequestID UNIQUEIDENTIFIER,
            @RequestHash BINARY(32), @CorrelationID UNIQUEIDENTIFIER
        AS
        BEGIN
            SET NOCOUNT ON;
            SET XACT_ABORT ON;

            DECLARE @Actor BIGINT = sec.CatalogSessionActor(@TokenHash);
            DECLARE @OrganizationID BIGINT = (
                SELECT OrganizationID FROM core.Organization WHERE PublicID = @OrganizationPublicID
            );

            IF @Actor IS NULL
            BEGIN
                SELECT 401 AS StatusCode;
                RETURN;
            END;
            IF sec.HasPermission(@Actor, ''catalog.item.manage'', @OrganizationID, NULL, NULL) = 0
            BEGIN
                SELECT 403 AS StatusCode;
                RETURN;
            END;

            BEGIN TRY
                BEGIN TRANSACTION;
                DECLARE @ItemPublicID UNIQUEIDENTIFIER, @PreviousHash BINARY(32);
                SELECT @PreviousHash = RequestHash, @ItemPublicID = ItemPublicID
                FROM catalog.ItemCreateRequest WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND UserAccountID = @Actor AND RequestID = @RequestID;

                IF @PreviousHash IS NOT NULL
                BEGIN
                    COMMIT TRANSACTION;
                    IF @PreviousHash = @RequestHash
                        SELECT 201 AS StatusCode, @ItemPublicID AS ItemPublicID;
                    ELSE
                        SELECT 409 AS StatusCode, ''idempotency_conflict'' AS ErrorCode;
                    RETURN;
                END;

                DECLARE @BaseUnitID BIGINT = (
                    SELECT UnitID FROM catalog.Unit
                    WHERE OrganizationID = @OrganizationID AND PublicID = @BaseUnitPublicID
                );
                EXEC catalog.CreateItem @OrganizationID, @BaseUnitID, @SKU, @NameAR, @NameEN, @TrackingMode,
                    @ItemPublicID OUTPUT, @ReturnResult = 0;

                INSERT catalog.ItemCreateRequest (OrganizationID, UserAccountID, RequestID, RequestHash, ItemPublicID)
                VALUES (@OrganizationID, @Actor, @RequestID, @RequestHash, @ItemPublicID);

                INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode, TargetPublicID, CorrelationID, Succeeded)
                VALUES (@OrganizationID, @Actor, ''catalog.item.create'', @ItemPublicID, @CorrelationID, 1);

                COMMIT TRANSACTION;
                SELECT 201 AS StatusCode, @ItemPublicID AS ItemPublicID;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                IF ERROR_NUMBER() = 50401
                    SELECT 400 AS StatusCode, ''invalid_base_unit'' AS ErrorCode;
                ELSE IF ERROR_NUMBER() = 2627 AND ERROR_MESSAGE() LIKE ''%UQ_CatalogItem_Organization_SKU%''
                    SELECT 409 AS StatusCode, ''duplicate_sku'' AS ErrorCode;
                ELSE
                    THROW;
            END CATCH;
        END;');

        EXEC(N'CREATE PROCEDURE catalog.ResolveSessionBarcode
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER, @Code VARCHAR(64)
        AS
        BEGIN
            SET NOCOUNT ON;
            DECLARE @Actor BIGINT = sec.CatalogSessionActor(@TokenHash);
            DECLARE @OrganizationID BIGINT = (
                SELECT OrganizationID FROM core.Organization WHERE PublicID = @OrganizationPublicID
            );

            IF @Actor IS NULL
                SELECT 401 AS StatusCode;
            ELSE IF sec.HasPermission(@Actor, ''catalog.read'', @OrganizationID, NULL, NULL) = 0
                SELECT 403 AS StatusCode;
            ELSE
            BEGIN
                SELECT 200 AS StatusCode, item.PublicID AS ItemPublicID, item.SKU, item.NameAR, item.NameEN,
                    item.TrackingMode, unit.PublicID AS UnitPublicID, barcode.BarcodeValue,
                    itemUnit.FactorToBase, itemUnit.CanSell, itemUnit.CanPurchase
                FROM catalog.Barcode AS barcode
                JOIN catalog.ItemUnit AS itemUnit ON itemUnit.OrganizationID = barcode.OrganizationID
                    AND itemUnit.ItemUnitID = barcode.ItemUnitID
                JOIN catalog.Item AS item ON item.OrganizationID = itemUnit.OrganizationID
                    AND item.ItemID = itemUnit.ItemID
                JOIN catalog.Unit AS unit ON unit.OrganizationID = itemUnit.OrganizationID
                    AND unit.UnitID = itemUnit.UnitID
                WHERE barcode.OrganizationID = @OrganizationID AND barcode.BarcodeValue = @Code
                  AND barcode.IsActive = 1 AND itemUnit.IsActive = 1 AND item.IsActive = 1 AND unit.IsActive = 1;
            END;
        END;');

        GRANT EXECUTE ON OBJECT::catalog.CreateSessionItem TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::catalog.ResolveSessionBarcode TO AEyeWebRuntime;

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'009_CatalogApi');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

