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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'013_CatalogBarcodes')
        THROW 50003, 'Apply migration 013 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'014_CatalogItemUnits')
    BEGIN
        EXEC(N'CREATE PROCEDURE catalog.SessionItemUnits
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @ItemPublicID UNIQUEIDENTIFIER, @UnitPublicID UNIQUEIDENTIFIER = NULL,
            @Factor DECIMAL(19,6) = NULL, @CanSell BIT = NULL, @CanPurchase BIT = NULL,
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
            DECLARE @Permission VARCHAR(100) = IIF(@UnitPublicID IS NULL, ''catalog.read'', ''catalog.item.manage'');
            IF sec.HasPermission(@Actor, @Permission, @OrganizationID, NULL, NULL) = 0
            BEGIN
                SELECT 403 AS StatusCode;
                RETURN;
            END;


            DECLARE @ItemID BIGINT, @BaseUnitID BIGINT;
            SELECT @ItemID = ItemID, @BaseUnitID = BaseUnitID FROM catalog.Item
            WHERE OrganizationID = @OrganizationID AND PublicID = @ItemPublicID;
            IF @ItemID IS NULL
            BEGIN
                SELECT 404 AS StatusCode;
                RETURN;
            END;

            IF @UnitPublicID IS NULL
            BEGIN
                SELECT 200 AS StatusCode, (
                    SELECT unit.PublicID AS id, unit.Code AS code, unit.NameAR AS name_ar, unit.NameEN AS name_en,
                        CONVERT(VARCHAR(21), mapping.FactorToBase) AS factor_to_base, mapping.CanSell AS can_sell,
                        mapping.CanPurchase AS can_purchase, mapping.IsActive AS is_active,
                        unit.IsActive AS unit_is_active, CAST(IIF(unit.UnitID = @BaseUnitID, 1, 0) AS BIT) AS is_base
                    FROM catalog.ItemUnit AS mapping
                    JOIN catalog.Unit AS unit ON unit.OrganizationID = mapping.OrganizationID AND unit.UnitID = mapping.UnitID
                    WHERE mapping.OrganizationID = @OrganizationID AND mapping.ItemID = @ItemID
                    ORDER BY IIF(unit.UnitID = @BaseUnitID, 0, 1), unit.Code
                    FOR JSON PATH, INCLUDE_NULL_VALUES
                ) AS Units;
                RETURN;
            END;

            BEGIN TRY
                BEGIN TRANSACTION;
                DECLARE @UnitID BIGINT, @UnitActive BIT;
                SELECT @UnitID = UnitID, @UnitActive = IsActive
                FROM catalog.Unit WHERE OrganizationID = @OrganizationID AND PublicID = @UnitPublicID;
                IF @UnitID IS NULL OR (@UnitActive = 0 AND @IsActive = 1)
                   OR @Factor IS NULL OR @Factor <= 0 OR @CanSell IS NULL OR @CanPurchase IS NULL OR @IsActive IS NULL
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT 400 AS StatusCode;
                    RETURN;
                END;
                IF @UnitID = @BaseUnitID
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT 409 AS StatusCode;
                    RETURN;
                END;

                DECLARE @MappingID BIGINT, @ExistingFactor DECIMAL(19,6), @ExistingSell BIT,
                    @ExistingPurchase BIT, @ExistingActive BIT, @Changed BIT = 0;
                SELECT @MappingID = ItemUnitID, @ExistingFactor = FactorToBase, @ExistingSell = CanSell,
                    @ExistingPurchase = CanPurchase, @ExistingActive = IsActive
                FROM catalog.ItemUnit WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND ItemID = @ItemID AND UnitID = @UnitID;

                IF @MappingID IS NULL
                BEGIN
                    INSERT catalog.ItemUnit (OrganizationID, ItemID, UnitID, FactorToBase, CanSell, CanPurchase, IsActive)
                    VALUES (@OrganizationID, @ItemID, @UnitID, @Factor, @CanSell, @CanPurchase, @IsActive);
                    SET @Changed = 1;
                END
                ELSE IF @ExistingFactor <> @Factor OR @ExistingSell <> @CanSell
                    OR @ExistingPurchase <> @CanPurchase OR @ExistingActive <> @IsActive
                BEGIN
                    UPDATE catalog.ItemUnit SET FactorToBase = @Factor, CanSell = @CanSell,
                        CanPurchase = @CanPurchase, IsActive = @IsActive WHERE ItemUnitID = @MappingID;
                    SET @Changed = 1;
                END;

                IF @Changed = 1
                    INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode,
                        TargetPublicID, CorrelationID, Succeeded, RedactedChanges)
                    VALUES (@OrganizationID, @Actor, ''catalog.item.unit.set'', @ItemPublicID, @CorrelationID, 1,
                        (SELECT @UnitPublicID AS unit_id, CONVERT(VARCHAR(21), @Factor) AS factor_to_base,
                            @CanSell AS can_sell, @CanPurchase AS can_purchase, @IsActive AS is_active
                         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER));

                COMMIT TRANSACTION;
                SELECT 200 AS StatusCode;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;
        END;');

        EXEC(N'ALTER PROCEDURE catalog.SessionItemBarcodes
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @ItemPublicID UNIQUEIDENTIFIER, @Code VARCHAR(64) = NULL,
            @IsActive BIT = NULL, @CorrelationID UNIQUEIDENTIFIER = NULL,
            @UnitPublicID UNIQUEIDENTIFIER = NULL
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
                    SELECT barcode.BarcodeValue AS code, unit.Code AS unit_code, unit.PublicID AS unit_id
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
                DECLARE @TargetMappingID BIGINT, @BarcodeID BIGINT, @AssignedMappingID BIGINT, @AssignedItemID BIGINT;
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

                    IF @BarcodeID IS NULL OR @UnitPublicID IS NOT NULL
                    BEGIN
                        SELECT @TargetMappingID = mapping.ItemUnitID
                        FROM catalog.Item AS item WITH (UPDLOCK, HOLDLOCK)
                        JOIN catalog.ItemUnit AS mapping ON mapping.OrganizationID = item.OrganizationID
                            AND mapping.ItemID = item.ItemID
                        JOIN catalog.Unit AS unit ON unit.OrganizationID = mapping.OrganizationID AND unit.UnitID = mapping.UnitID
                        WHERE item.OrganizationID = @OrganizationID AND item.ItemID = @ItemID
                            AND item.IsActive = 1 AND mapping.IsActive = 1 AND unit.IsActive = 1
                            AND ((@UnitPublicID IS NULL AND mapping.UnitID = item.BaseUnitID) OR unit.PublicID = @UnitPublicID);
                        IF @TargetMappingID IS NULL
                        BEGIN
                            ROLLBACK TRANSACTION;
                            SELECT 422 AS StatusCode;
                            RETURN;
                        END;

                        IF @BarcodeID IS NOT NULL AND @AssignedMappingID <> @TargetMappingID
                        BEGIN
                            ROLLBACK TRANSACTION;
                            SELECT 409 AS StatusCode;
                            RETURN;
                        END;

                        IF @BarcodeID IS NULL
                            INSERT catalog.Barcode (OrganizationID, ItemUnitID, BarcodeValue)
                            VALUES (@OrganizationID, @TargetMappingID, @Code);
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

        GRANT EXECUTE ON OBJECT::catalog.SessionItemUnits TO AEyeWebRuntime;
        INSERT ops.SchemaMigration (MigrationID) VALUES (N'014_CatalogItemUnits');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

