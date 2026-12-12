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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'015_CatalogImport')
        THROW 50003, 'Apply migration 015 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'016_CatalogBulkUpdates')
    BEGIN
        EXEC(N'ALTER PROCEDURE catalog.ImportSessionItems
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @Rows NVARCHAR(MAX), @Commit BIT, @RequestID UNIQUEIDENTIFIER,
            @RequestHash BINARY(32), @CorrelationID UNIQUEIDENTIFIER,
            @UpdateExisting BIT = 0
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

            DECLARE @Input TABLE (
                RowNumber INT PRIMARY KEY, SKU NVARCHAR(64) COLLATE Latin1_General_100_CI_AS NOT NULL,
                CategoryCode NVARCHAR(64) COLLATE Latin1_General_100_CI_AS NOT NULL,
                UnitCode NVARCHAR(32) COLLATE Latin1_General_100_CI_AS NOT NULL,
                NameAR NVARCHAR(200), NameEN NVARCHAR(200),
                Barcode VARCHAR(64) COLLATE Latin1_General_100_BIN2,
                CategoryID BIGINT, UnitID BIGINT, ItemID BIGINT, ExistingBaseUnitID BIGINT,
                ExistingItemActive BIT, BaseMappingID BIGINT, BaseMappingActive BIT
            );
            INSERT @Input (RowNumber, SKU, CategoryCode, UnitCode, NameAR, NameEN, Barcode)
            SELECT RowNumber, SKU, CategoryCode, UnitCode, NameAR, NameEN, Barcode FROM OPENJSON(@Rows)
            WITH (
                RowNumber INT ''$.row'', SKU NVARCHAR(64) ''$.sku'', CategoryCode NVARCHAR(64) ''$.category_code'',
                UnitCode NVARCHAR(32) ''$.unit_code'', NameAR NVARCHAR(200) ''$.name_ar'',
                NameEN NVARCHAR(200) ''$.name_en'', Barcode VARCHAR(64) ''$.barcode''
            );
            DECLARE @Count INT = @@ROWCOUNT;
            IF @Count = 0 AND @Commit = 0
            BEGIN
                SELECT 200 AS StatusCode, CAST(NULL AS NVARCHAR(MAX)) AS Errors;
                RETURN;
            END;
            IF @Count NOT BETWEEN 1 AND 200
            BEGIN
                SELECT 400 AS StatusCode;
                RETURN;
            END;

            BEGIN TRY
                IF @Commit = 1
                BEGIN
                    BEGIN TRANSACTION;
                    DECLARE @PreviousHash BINARY(32), @PreviousCount INT;
                    SELECT @PreviousHash = RequestHash, @PreviousCount = ImportedCount
                    FROM catalog.ItemImportRequest WITH (UPDLOCK, HOLDLOCK)
                    WHERE OrganizationID = @OrganizationID AND UserAccountID = @Actor AND RequestID = @RequestID;

                    IF @PreviousHash IS NOT NULL
                    BEGIN
                        COMMIT TRANSACTION;
                        IF @PreviousHash = @RequestHash SELECT 201 AS StatusCode, @PreviousCount AS ImportedCount;
                        ELSE SELECT 409 AS StatusCode, ''idempotency_conflict'' AS ErrorCode;
                        RETURN;
                    END;
                END;

                UPDATE input
                SET CategoryID = category.CategoryID, UnitID = unit.UnitID
                FROM @Input AS input
                LEFT JOIN catalog.Category AS category ON category.OrganizationID = @OrganizationID AND category.Code = input.CategoryCode
                LEFT JOIN catalog.Unit AS unit WITH (HOLDLOCK)
                    ON unit.OrganizationID = @OrganizationID AND unit.Code = input.UnitCode AND unit.IsActive = 1;

                IF @UpdateExisting = 1
                    UPDATE input
                    SET ItemID = item.ItemID, ExistingBaseUnitID = item.BaseUnitID, ExistingItemActive = item.IsActive,
                        BaseMappingID = mapping.ItemUnitID, BaseMappingActive = mapping.IsActive
                    FROM @Input AS input
                    LEFT JOIN catalog.Item AS item WITH (UPDLOCK, HOLDLOCK)
                        ON item.OrganizationID = @OrganizationID AND item.SKU = input.SKU
                    LEFT JOIN catalog.ItemUnit AS mapping WITH (HOLDLOCK)
                        ON mapping.OrganizationID = @OrganizationID AND mapping.ItemID = item.ItemID
                        AND mapping.UnitID = item.BaseUnitID;

                DECLARE @Errors TABLE (RowNumber INT, FieldName VARCHAR(32), ErrorCode VARCHAR(32));
                INSERT @Errors
                SELECT RowNumber, ''category_code'', ''invalid_category'' FROM @Input WHERE CategoryID IS NULL
                UNION ALL SELECT RowNumber, ''unit_code'', ''invalid_base_unit'' FROM @Input WHERE UnitID IS NULL
                UNION ALL SELECT input.RowNumber, ''sku'', ''duplicate_sku_in_file'' FROM @Input AS input
                    WHERE EXISTS (SELECT 1 FROM @Input AS other WHERE other.SKU = input.SKU AND other.RowNumber <> input.RowNumber)
                UNION ALL SELECT input.RowNumber, ''sku'', ''duplicate_sku'' FROM @Input AS input
                    WHERE @UpdateExisting = 0 AND EXISTS (SELECT 1 FROM catalog.Item WHERE OrganizationID = @OrganizationID AND SKU = input.SKU)
                UNION ALL SELECT RowNumber, ''sku'', ''item_not_found'' FROM @Input WHERE @UpdateExisting = 1 AND ItemID IS NULL
                UNION ALL SELECT RowNumber, ''unit_code'', ''base_unit_locked'' FROM @Input
                    WHERE @UpdateExisting = 1 AND UnitID <> ExistingBaseUnitID
                UNION ALL SELECT RowNumber, ''barcode'', ''barcode_unit_inactive'' FROM @Input
                    WHERE @UpdateExisting = 1 AND ItemID IS NOT NULL AND Barcode IS NOT NULL
                        AND (ExistingItemActive = 0 OR BaseMappingID IS NULL OR BaseMappingActive = 0)
                UNION ALL SELECT input.RowNumber, ''barcode'', ''duplicate_barcode_in_file'' FROM @Input AS input
                    WHERE EXISTS (SELECT 1 FROM @Input AS other WHERE other.Barcode = input.Barcode AND other.RowNumber <> input.RowNumber)
                UNION ALL SELECT input.RowNumber, ''barcode'', ''barcode_in_use'' FROM @Input AS input
                    WHERE EXISTS (SELECT 1 FROM catalog.Barcode WHERE OrganizationID = @OrganizationID
                        AND BarcodeValue = input.Barcode AND IsActive = 1
                        AND (@UpdateExisting = 0 OR input.BaseMappingID IS NULL OR ItemUnitID <> input.BaseMappingID));

                IF @Commit = 0 OR EXISTS (SELECT 1 FROM @Errors)
                BEGIN
                    IF @Commit = 1 ROLLBACK TRANSACTION;
                SELECT IIF(@Commit = 1, 422, 200) AS StatusCode,
                        (SELECT RowNumber AS [row], FieldName AS field, ErrorCode AS code
                         FROM @Errors ORDER BY RowNumber, FieldName, ErrorCode FOR JSON PATH) AS Errors;
                    RETURN;
                END;

                DECLARE @Affected TABLE (
                    ItemID BIGINT PRIMARY KEY, PublicID UNIQUEIDENTIFIER,
                    SKU NVARCHAR(64) COLLATE Latin1_General_100_CI_AS UNIQUE
                );
                DECLARE @Mappings TABLE (ItemID BIGINT PRIMARY KEY, ItemUnitID BIGINT);

                IF @UpdateExisting = 1
                BEGIN
                    UPDATE item
                    SET NameAR = COALESCE(input.NameAR, item.NameAR), NameEN = COALESCE(input.NameEN, item.NameEN)
                    OUTPUT inserted.ItemID, inserted.PublicID, inserted.SKU INTO @Affected
                    FROM catalog.Item AS item JOIN @Input AS input ON input.ItemID = item.ItemID
                    WHERE item.OrganizationID = @OrganizationID;

                    INSERT @Mappings (ItemID, ItemUnitID)
                    SELECT ItemID, BaseMappingID FROM @Input WHERE BaseMappingID IS NOT NULL;
                END
                ELSE
                BEGIN
                    INSERT catalog.Item (OrganizationID, BaseUnitID, SKU, NameAR, NameEN)
                    OUTPUT inserted.ItemID, inserted.PublicID, inserted.SKU INTO @Affected
                    SELECT @OrganizationID, UnitID, SKU, NameAR, NameEN FROM @Input;

                    INSERT catalog.ItemUnit (OrganizationID, ItemID, UnitID, FactorToBase)
                    OUTPUT inserted.ItemID, inserted.ItemUnitID INTO @Mappings
                    SELECT @OrganizationID, affected.ItemID, input.UnitID, 1
                    FROM @Affected AS affected JOIN @Input AS input ON input.SKU = affected.SKU;
                END;

                INSERT catalog.ItemCategory (OrganizationID, ItemID, CategoryID)
                SELECT @OrganizationID, affected.ItemID, input.CategoryID
                FROM @Affected AS affected JOIN @Input AS input ON input.SKU = affected.SKU
                WHERE NOT EXISTS (
                    SELECT 1 FROM catalog.ItemCategory WHERE OrganizationID = @OrganizationID
                        AND ItemID = affected.ItemID AND CategoryID = input.CategoryID
                );

                INSERT catalog.Barcode (OrganizationID, ItemUnitID, BarcodeValue)
                SELECT @OrganizationID, mapping.ItemUnitID, input.Barcode
                FROM @Mappings AS mapping JOIN @Affected AS affected ON affected.ItemID = mapping.ItemID
                JOIN @Input AS input ON input.SKU = affected.SKU
                WHERE input.Barcode IS NOT NULL AND NOT EXISTS (
                    SELECT 1 FROM catalog.Barcode WHERE OrganizationID = @OrganizationID
                        AND BarcodeValue = input.Barcode AND ItemUnitID = mapping.ItemUnitID AND IsActive = 1
                );

                INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode,
                    TargetPublicID, CorrelationID, Succeeded, RedactedChanges)
                SELECT @OrganizationID, @Actor, IIF(@UpdateExisting = 1, ''catalog.item.import.update'', ''catalog.item.import''),
                    affected.PublicID, @CorrelationID, 1,
                    (SELECT input.RowNumber AS source_row, input.CategoryCode AS category_code,
                        input.Barcode AS barcode FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                FROM @Affected AS affected JOIN @Input AS input ON input.SKU = affected.SKU;

                INSERT catalog.ItemImportRequest (OrganizationID, UserAccountID, RequestID, RequestHash, ImportedCount)
                VALUES (@OrganizationID, @Actor, @RequestID, @RequestHash, @Count);
                COMMIT TRANSACTION;
                SELECT 201 AS StatusCode, @Count AS ImportedCount;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                IF ERROR_NUMBER() IN (2601, 2627)
                    SELECT 409 AS StatusCode, ''import_conflict'' AS ErrorCode;
                ELSE
                    THROW;
            END CATCH;
        END;');

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'016_CatalogBulkUpdates');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

