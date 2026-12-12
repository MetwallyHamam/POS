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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'012_CatalogItemEditor')
        THROW 50003, 'Apply migration 012 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'013_CatalogBarcodes')
    BEGIN
        EXEC(N'CREATE PROCEDURE catalog.SessionItemBarcodes
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @ItemPublicID UNIQUEIDENTIFIER, @Code VARCHAR(64) = NULL,
            @IsActive BIT = NULL, @CorrelationID UNIQUEIDENTIFIER = NULL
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
            DECLARE @Permission VARCHAR(100) = IIF(@Code IS NULL, ''catalog.read'', ''catalog.item.manage'');
            IF sec.HasPermission(@Actor, @Permission, @OrganizationID, NULL, NULL) = 0
            BEGIN
                SELECT 403 AS StatusCode;
                RETURN;
            END;

            DECLARE @ItemID BIGINT = (
                SELECT ItemID FROM catalog.Item WHERE OrganizationID = @OrganizationID AND PublicID = @ItemPublicID
            );
            IF @ItemID IS NULL
            BEGIN
                SELECT 404 AS StatusCode;
                RETURN;
            END;

            IF @Code IS NULL
            BEGIN
                SELECT 200 AS StatusCode, (
                    SELECT barcode.BarcodeValue AS code, unit.Code AS unit_code
                    FROM catalog.Barcode AS barcode
                    JOIN catalog.ItemUnit AS mapping ON mapping.OrganizationID = barcode.OrganizationID
                        AND mapping.ItemUnitID = barcode.ItemUnitID
                    JOIN catalog.Unit AS unit ON unit.OrganizationID = mapping.OrganizationID AND unit.UnitID = mapping.UnitID
                    WHERE barcode.OrganizationID = @OrganizationID AND mapping.ItemID = @ItemID
                        AND barcode.IsActive = 1
                    ORDER BY barcode.BarcodeValue FOR JSON PATH
                ) AS Barcodes;
                RETURN;
            END;

            BEGIN TRY
                BEGIN TRANSACTION;
                DECLARE @BaseMappingID BIGINT, @BarcodeID BIGINT, @AssignedMappingID BIGINT, @AssignedItemID BIGINT;
                SELECT @BarcodeID = BarcodeID, @AssignedMappingID = ItemUnitID
                FROM catalog.Barcode WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND BarcodeValue = @Code AND IsActive = 1;

                SELECT @AssignedItemID = ItemID FROM catalog.ItemUnit
                WHERE OrganizationID = @OrganizationID AND ItemUnitID = @AssignedMappingID;

                IF @IsActive = 1
                BEGIN
                    IF @BarcodeID IS NOT NULL AND @AssignedItemID <> @ItemID
                    BEGIN
                        ROLLBACK TRANSACTION;
                        SELECT 409 AS StatusCode;
                        RETURN;
                    END;

                    IF @BarcodeID IS NULL
                    BEGIN
                        SELECT @BaseMappingID = mapping.ItemUnitID
                        FROM catalog.Item AS item WITH (UPDLOCK, HOLDLOCK)
                        JOIN catalog.ItemUnit AS mapping ON mapping.OrganizationID = item.OrganizationID
                            AND mapping.ItemID = item.ItemID AND mapping.UnitID = item.BaseUnitID
                        JOIN catalog.Unit AS unit ON unit.OrganizationID = mapping.OrganizationID AND unit.UnitID = mapping.UnitID
                        WHERE item.OrganizationID = @OrganizationID AND item.ItemID = @ItemID
                            AND item.IsActive = 1 AND mapping.IsActive = 1 AND unit.IsActive = 1;
                        IF @BaseMappingID IS NULL
                        BEGIN
                            ROLLBACK TRANSACTION;
                            SELECT 422 AS StatusCode;
                            RETURN;
                        END;

                        INSERT catalog.Barcode (OrganizationID, ItemUnitID, BarcodeValue)
                        VALUES (@OrganizationID, @BaseMappingID, @Code);
                    END;
                END
                ELSE IF @AssignedItemID = @ItemID
                    UPDATE catalog.Barcode SET IsActive = 0 WHERE BarcodeID = @BarcodeID;

                IF (@IsActive = 1 AND @BarcodeID IS NULL) OR (@IsActive = 0 AND @AssignedItemID = @ItemID)
                    INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode,
                        TargetPublicID, CorrelationID, Succeeded, RedactedChanges)
                    VALUES (@OrganizationID, @Actor, ''catalog.item.barcode.set'', @ItemPublicID, @CorrelationID, 1,
                        JSON_MODIFY(JSON_MODIFY(N''{}'', ''$.code'', @Code), ''$.is_active'', @IsActive));

                COMMIT TRANSACTION;
                SELECT 200 AS StatusCode;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;
        END;');

        GRANT EXECUTE ON OBJECT::catalog.SessionItemBarcodes TO AEyeWebRuntime;
        INSERT ops.SchemaMigration (MigrationID) VALUES (N'013_CatalogBarcodes');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

