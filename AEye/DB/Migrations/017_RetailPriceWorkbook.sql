SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'AEye'
   AND (DB_NAME() NOT LIKE N'AEye[_]InstallProbe[_]%'
        OR COALESCE(CONVERT(SYSNAME, SESSION_CONTEXT(N'AEye.InstallProbe')), N'') <> DB_NAME())
    THROW 50001, 'Run this migration against AEye or an explicitly enabled install probe.', 1;

BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Lock INT;
    EXEC @Lock = sys.sp_getapplock @Resource = N'AEye.DatabaseMigrations',
        @LockMode = N'Exclusive', @LockOwner = N'Transaction', @LockTimeout = 10000;
    IF @Lock < 0 THROW 50002, 'Could not acquire the database migration lock.', 1;
    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'016_CatalogBulkUpdates')
        THROW 50003, 'Apply migration 016 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'017_RetailPriceWorkbook')
    BEGIN
        IF SCHEMA_ID(N'pricing') IS NULL EXEC(N'CREATE SCHEMA pricing AUTHORIZATION dbo;');
        CREATE TABLE pricing.ItemPrice (
            PriceID BIGINT IDENTITY PRIMARY KEY,
            OrganizationID BIGINT NOT NULL,
            ItemUnitID BIGINT NOT NULL,
            Currency CHAR(3) NOT NULL,
            Amount DECIMAL(19,4) NOT NULL CHECK (Amount >= 0),
            PriceDateFrom DATETIMEOFFSET(0) NOT NULL,
            PriceDateTo DATETIMEOFFSET(0) NULL,
            FOREIGN KEY (OrganizationID, ItemUnitID) REFERENCES catalog.ItemUnit (OrganizationID, ItemUnitID),
            CHECK (PriceDateTo IS NULL OR PriceDateFrom < PriceDateTo),
            UNIQUE (OrganizationID, ItemUnitID, Currency, PriceDateFrom)
        );
        CREATE UNIQUE INDEX UX_ItemPrice_Open ON pricing.ItemPrice (OrganizationID, ItemUnitID, Currency)
            WHERE PriceDateTo IS NULL;

        CREATE TABLE pricing.WorkbookRequest (
            OrganizationID BIGINT NOT NULL,
            ActorID BIGINT NOT NULL,
            RequestID UNIQUEIDENTIFIER NOT NULL,
            RequestHash BINARY(32) NOT NULL,
            Result NVARCHAR(MAX) NOT NULL,
            PRIMARY KEY (OrganizationID, ActorID, RequestID)
        );

        EXEC(N'CREATE PROCEDURE pricing.Workbook
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @Currency CHAR(3), @Action VARCHAR(8), @Rows NVARCHAR(MAX),
            @RequestID UNIQUEIDENTIFIER, @RequestHash BINARY(32), @CorrelationID UNIQUEIDENTIFIER
        AS
        BEGIN
            SET NOCOUNT ON;
            SET XACT_ABORT ON;
            DECLARE @Actor BIGINT = sec.CatalogSessionActor(@TokenHash);
            DECLARE @Org BIGINT = (SELECT OrganizationID FROM core.Organization WHERE PublicID = @OrganizationPublicID);
            IF @Actor IS NULL BEGIN SELECT 401 AS StatusCode; RETURN; END;
            IF @Org IS NULL OR ISNULL(sec.HasPermission(@Actor, ''catalog.item.manage'', @Org, NULL, NULL), 0) = 0
            BEGIN SELECT 403 AS StatusCode; RETURN; END;
            IF @Action IS NULL OR @Action NOT IN (''export'', ''quote'', ''preview'', ''commit'')
                OR (@Action = ''commit'' AND (@RequestID IS NULL OR @RequestHash IS NULL OR @CorrelationID IS NULL))
            BEGIN SELECT 400 AS StatusCode; RETURN; END;
        
            IF @Action IN (''export'', ''quote'')
            BEGIN
                DECLARE @Now DATETIMEOFFSET(7) = SYSDATETIMEOFFSET();
                SELECT 200 AS StatusCode, (
                    SELECT TOP (1001) item.SKU AS sku, unit.Code AS unit_code,
                        JSON_QUERY((SELECT category.Code AS code FROM catalog.ItemCategory AS link
                            JOIN catalog.Category AS category ON category.OrganizationID = link.OrganizationID
                                AND category.CategoryID = link.CategoryID
                            WHERE link.OrganizationID = @Org AND link.ItemID = item.ItemID
                            ORDER BY category.Code FOR JSON PATH)) AS categories,
                        CONVERT(VARCHAR(20), active.PriceID) AS active_price_id,
                        CONVERT(VARCHAR(24), active.Amount) AS current_price,
                        CONVERT(VARCHAR(40), active.PriceDateFrom, 127) AS price_date_from,
                        CONVERT(VARCHAR(40), active.PriceDateTo, 127) AS price_date_to,
                        CONVERT(VARCHAR(20), latest.PriceID) AS open_price_id,
                        CONVERT(VARCHAR(40), latest.PriceDateFrom, 127) AS open_price_date_from,
                        CONVERT(VARCHAR(24), latest.Amount) AS open_price
                    FROM catalog.ItemUnit AS mapping
                    JOIN catalog.Item AS item ON item.OrganizationID = @Org AND item.ItemID = mapping.ItemID
                    JOIN catalog.Unit AS unit ON unit.OrganizationID = @Org AND unit.UnitID = mapping.UnitID
                    LEFT JOIN pricing.ItemPrice AS latest ON latest.OrganizationID = @Org
                        AND latest.ItemUnitID = mapping.ItemUnitID AND latest.Currency = @Currency AND latest.PriceDateTo IS NULL
                    LEFT JOIN pricing.ItemPrice AS active ON active.OrganizationID = @Org
                        AND active.ItemUnitID = mapping.ItemUnitID AND active.Currency = @Currency
                        AND active.PriceDateFrom <= @Now AND (active.PriceDateTo IS NULL OR @Now < active.PriceDateTo)
                    WHERE mapping.OrganizationID = @Org AND mapping.IsActive = 1 AND mapping.CanSell = 1
                        AND item.IsActive = 1 AND unit.IsActive = 1
                        AND (
                            EXISTS (SELECT 1 FROM OPENJSON(@Rows, ''$.items'') AS selection
                                WHERE item.SKU = selection.value COLLATE Latin1_General_100_CI_AS)
                            OR EXISTS (SELECT 1 FROM catalog.ItemCategory AS link
                                JOIN catalog.Category AS category ON category.OrganizationID = @Org AND category.CategoryID = link.CategoryID
                                JOIN OPENJSON(@Rows, ''$.categories'') AS selection
                                    ON category.Code = selection.value COLLATE Latin1_General_100_CI_AS
                                WHERE link.OrganizationID = @Org AND link.ItemID = item.ItemID)
                        )
                        AND (@Action = ''export'' OR (unit.Code = JSON_VALUE(@Rows, ''$.unit'')
                            COLLATE Latin1_General_100_CI_AS AND active.PriceID IS NOT NULL))
                    ORDER BY item.SKU, unit.Code FOR JSON PATH
                ) AS Result;
                RETURN;
            END;
        
            BEGIN TRANSACTION;
            DECLARE @Lock INT, @LockName NVARCHAR(255) = CONCAT(N''AEye.Pricing.'', @Org, N''.'', @Currency);
            EXEC @Lock = sys.sp_getapplock @Resource = @LockName, @LockMode = ''Exclusive'', @LockTimeout = 10000;
            IF @Lock < 0 THROW 50117, ''Could not acquire the pricing lock.'', 1;
        
            IF @Action = ''commit'' AND EXISTS (
                SELECT 1 FROM pricing.WorkbookRequest WHERE OrganizationID = @Org AND ActorID = @Actor AND RequestID = @RequestID)
            BEGIN
                SELECT CASE WHEN RequestHash = @RequestHash THEN 201 ELSE 409 END AS StatusCode, Result
                FROM pricing.WorkbookRequest WHERE OrganizationID = @Org AND ActorID = @Actor AND RequestID = @RequestID;
                COMMIT TRANSACTION;
                RETURN;
            END;
        
            DECLARE @Input TABLE (
                RowNumber INT NOT NULL, SKU NVARCHAR(64) COLLATE Latin1_General_100_CI_AS NOT NULL,
                UnitCode NVARCHAR(32) COLLATE Latin1_General_100_CI_AS NOT NULL,
                Amount DECIMAL(19,4) NOT NULL, StartsAt DATETIMEOFFSET(0) NOT NULL,
                ExpectedID BIGINT NULL, ItemUnitID BIGINT NULL, CurrentID BIGINT NULL,
                PriorStart DATETIMEOFFSET(0) NULL, PriorAmount DECIMAL(19,4) NULL
            );
            INSERT @Input (RowNumber, SKU, UnitCode, Amount, StartsAt, ExpectedID, ItemUnitID, CurrentID, PriorStart, PriorAmount)
            SELECT input.RowNumber, input.SKU, input.UnitCode, input.Amount, input.StartsAt, input.ExpectedID,
                mapping.ItemUnitID, latest.PriceID, latest.PriceDateFrom, latest.Amount
            FROM OPENJSON(@Rows) WITH (
                RowNumber INT ''$.row'', SKU NVARCHAR(64) ''$.sku'', UnitCode NVARCHAR(32) ''$.unit_code'',
                Amount DECIMAL(19,4) ''$.amount'', StartsAt DATETIMEOFFSET(0) ''$.starts_at'', ExpectedID BIGINT ''$.expected_id''
            ) AS input
            LEFT JOIN catalog.Item AS item WITH (HOLDLOCK) ON item.OrganizationID = @Org AND item.SKU = input.SKU AND item.IsActive = 1
            LEFT JOIN catalog.Unit AS unit WITH (HOLDLOCK) ON unit.OrganizationID = @Org AND unit.Code = input.UnitCode AND unit.IsActive = 1
            LEFT JOIN catalog.ItemUnit AS mapping WITH (HOLDLOCK) ON mapping.OrganizationID = @Org AND mapping.ItemID = item.ItemID
                AND mapping.UnitID = unit.UnitID AND mapping.IsActive = 1 AND mapping.CanSell = 1
            LEFT JOIN pricing.ItemPrice AS latest ON latest.OrganizationID = @Org AND latest.ItemUnitID = mapping.ItemUnitID
                AND latest.Currency = @Currency AND latest.PriceDateTo IS NULL;
                IF @@ROWCOUNT NOT BETWEEN 1 AND 1000
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT 400 AS StatusCode;
                    RETURN;
                END;
        
            DECLARE @Result NVARCHAR(MAX);
            SELECT @Result = (
                SELECT RowNumber AS [row], SKU AS sku, UnitCode AS unit_code,
                    CONVERT(VARCHAR(24), PriorAmount) AS old_price, CONVERT(VARCHAR(24), Amount) AS new_price,
                    CONVERT(VARCHAR(40), StartsAt, 127) AS starts_at,
                    CASE WHEN ItemUnitID IS NULL THEN ''unknown_sellable_item_unit''
                        WHEN ISNULL(ExpectedID, 0) <> ISNULL(CurrentID, 0) THEN ''stale_open_price''
                        WHEN StartsAt <= PriorStart THEN ''invalid_effective_date''
                        WHEN COUNT(*) OVER (PARTITION BY ItemUnitID) > 1 THEN ''duplicate_item_unit''
                    END AS error
                FROM @Input ORDER BY RowNumber, SKU, UnitCode FOR JSON PATH
            );
            IF @Action = ''preview'' OR EXISTS (SELECT 1 FROM OPENJSON(@Result) WHERE JSON_VALUE(value, ''$.error'') IS NOT NULL)
            BEGIN
                SELECT CASE WHEN @Action = ''preview'' THEN 200 ELSE 422 END AS StatusCode, @Result AS Result;
                COMMIT TRANSACTION;
                RETURN;
            END;
        
            UPDATE price SET PriceDateTo = input.StartsAt
            FROM pricing.ItemPrice AS price JOIN @Input AS input ON price.PriceID = input.CurrentID;
            INSERT pricing.ItemPrice (OrganizationID, ItemUnitID, Currency, Amount, PriceDateFrom)
            SELECT @Org, ItemUnitID, @Currency, Amount, StartsAt FROM @Input;
        
            INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode, CorrelationID, Succeeded, RedactedChanges)
            SELECT @Org, @Actor, ''pricing.workbook.import'', @CorrelationID, 1,
                (SELECT @Currency AS currency, input.SKU AS sku, input.UnitCode AS unit_code,
                    input.PriorAmount AS old_price, input.Amount AS new_price, input.StartsAt AS price_date_from
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
            FROM @Input AS input;
            INSERT pricing.WorkbookRequest (OrganizationID, ActorID, RequestID, RequestHash, Result)
            VALUES (@Org, @Actor, @RequestID, @RequestHash, @Result);
            COMMIT TRANSACTION;
            SELECT 201 AS StatusCode, @Result AS Result;
        END;');
        GRANT EXECUTE ON OBJECT::pricing.Workbook TO AEyeWebRuntime;
        INSERT ops.SchemaMigration (MigrationID) VALUES (N'017_RetailPriceWorkbook');
    END;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
