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
    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'017_RetailPriceWorkbook')
        THROW 50003, 'Apply migration 017 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'018_RetailTaxQuotes')
    BEGIN
        CREATE TABLE pricing.TaxPolicy (
            TaxPolicyID BIGINT IDENTITY PRIMARY KEY,
            OrganizationID BIGINT NOT NULL REFERENCES core.Organization (OrganizationID),
            Currency CHAR(3) NOT NULL,
            Rate DECIMAL(12,8) NOT NULL CHECK (Rate >= 0),
            IsInclusive BIT NOT NULL,
            CurrencyScale TINYINT NOT NULL CHECK (CurrencyScale <= 4),
            PublishedAt DATETIMEOFFSET(3) NOT NULL DEFAULT SYSDATETIMEOFFSET()
        );
        CREATE INDEX IX_TaxPolicy_Scope ON pricing.TaxPolicy (OrganizationID, Currency, TaxPolicyID DESC);

        EXEC(N'CREATE PROCEDURE pricing.SessionQuote
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER, @Currency CHAR(3),
            @SKU NVARCHAR(64), @UnitCode NVARCHAR(32), @Rate DECIMAL(12,8) = NULL,
            @Inclusive BIT = NULL, @CurrencyScale TINYINT = NULL, @CorrelationID UNIQUEIDENTIFIER = NULL
        AS
        BEGIN
            SET NOCOUNT ON;
            SET XACT_ABORT ON;
        
            DECLARE @Actor BIGINT = sec.CatalogSessionActor(@TokenHash);
            DECLARE @Org BIGINT = (SELECT OrganizationID FROM core.Organization WHERE PublicID = @OrganizationPublicID);
            IF @Actor IS NULL BEGIN SELECT 401 AS StatusCode; RETURN; END;
            DECLARE @Permission VARCHAR(100) = CASE WHEN @Rate IS NULL THEN ''pricing.quote'' ELSE ''pricing.publish'' END;
            IF @Org IS NULL OR ISNULL(sec.HasPermission(@Actor, @Permission, @Org, NULL, NULL), 0) = 0
            BEGIN SELECT 403 AS StatusCode; RETURN; END;
        
            IF @Rate IS NOT NULL
            BEGIN
                IF @Rate < 0 OR @Inclusive IS NULL OR @CurrencyScale IS NULL OR @CurrencyScale > 4 OR @CorrelationID IS NULL
                BEGIN SELECT 400 AS StatusCode; RETURN; END;
                BEGIN TRANSACTION;
                DECLARE @Lock INT, @LockName NVARCHAR(255) = CONCAT(N''AEye.Pricing.'', @Org, N''.'', @Currency);
                EXEC @Lock = sys.sp_getapplock @Resource = @LockName, @LockMode = N''Exclusive'', @LockTimeout = 10000;
                IF @Lock < 0 THROW 50118, ''Could not acquire the pricing lock.'', 1;
        
                DECLARE @PolicyID BIGINT;
                SELECT TOP (1) @PolicyID = TaxPolicyID FROM pricing.TaxPolicy
                WHERE OrganizationID = @Org AND Currency = @Currency
                ORDER BY TaxPolicyID DESC;
                IF EXISTS (
                    SELECT 1 FROM pricing.TaxPolicy WHERE TaxPolicyID = @PolicyID AND Rate = @Rate
                        AND IsInclusive = @Inclusive AND CurrencyScale = @CurrencyScale
                )
                BEGIN
                    COMMIT TRANSACTION;
                    SELECT 200 AS StatusCode, CONVERT(VARCHAR(20), @PolicyID) AS PolicyVersion;
                    RETURN;
                END;
        
                INSERT pricing.TaxPolicy (OrganizationID, Currency, Rate, IsInclusive, CurrencyScale)
                VALUES (@Org, @Currency, @Rate, @Inclusive, @CurrencyScale);
                SET @PolicyID = SCOPE_IDENTITY();
                INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode, CorrelationID, Succeeded, RedactedChanges)
                VALUES (@Org, @Actor, ''pricing.tax-policy.publish'', @CorrelationID, 1,
                    (SELECT @Currency AS currency, @PolicyID AS policy_version, @Rate AS rate,
                        @Inclusive AS tax_inclusive, @CurrencyScale AS currency_scale FOR JSON PATH, WITHOUT_ARRAY_WRAPPER));
                COMMIT TRANSACTION;
                SELECT 201 AS StatusCode, CONVERT(VARCHAR(20), @PolicyID) AS PolicyVersion;
                RETURN;
            END;
        
            DECLARE @Now DATETIMEOFFSET(7) = SYSDATETIMEOFFSET(), @Result NVARCHAR(MAX), @TaxPolicy BIGINT;
            SELECT TOP (1) @TaxPolicy = TaxPolicyID FROM pricing.TaxPolicy
            WHERE OrganizationID = @Org AND Currency = @Currency
            ORDER BY TaxPolicyID DESC;
        
            IF @TaxPolicy IS NULL BEGIN SELECT 409 AS StatusCode; RETURN; END;
        
            SELECT @Result = (
                SELECT CONVERT(VARCHAR(20), price.PriceID) AS price_id,
                    CONVERT(VARCHAR(24), price.Amount) AS unit_price,
                    CONVERT(VARCHAR(40), price.PriceDateFrom, 127) AS price_date_from,
                    CONVERT(VARCHAR(40), price.PriceDateTo, 127) AS price_date_to,
                    CONVERT(VARCHAR(40), @Now, 127) AS quoted_at,
                    CONVERT(VARCHAR(36), item.PublicID) AS item_id, item.SKU AS sku,
                    item.NameAR AS name_ar, item.NameEN AS name_en,
                    CONVERT(VARCHAR(36), unit.PublicID) AS unit_id, unit.Code AS unit_code,
                    CONVERT(VARCHAR(24), mapping.FactorToBase) AS factor_to_base,
                    CONVERT(VARCHAR(20), policy.TaxPolicyID) AS tax_policy_version, policy.Rate AS tax_rate,
                    policy.IsInclusive AS tax_inclusive, policy.CurrencyScale AS currency_scale
                FROM catalog.Item AS item
                JOIN catalog.ItemUnit AS mapping ON mapping.OrganizationID = @Org AND mapping.ItemID = item.ItemID
                JOIN catalog.Unit AS unit ON unit.OrganizationID = @Org AND unit.UnitID = mapping.UnitID
                JOIN pricing.ItemPrice AS price ON price.OrganizationID = @Org AND price.ItemUnitID = mapping.ItemUnitID
                JOIN pricing.TaxPolicy AS policy ON policy.TaxPolicyID = @TaxPolicy
                WHERE item.OrganizationID = @Org AND item.SKU = @SKU AND unit.Code = @UnitCode
                    AND item.IsActive = 1 AND mapping.IsActive = 1 AND mapping.CanSell = 1 AND unit.IsActive = 1
                    AND price.Currency = @Currency AND price.PriceDateFrom <= @Now
                    AND (price.PriceDateTo IS NULL OR @Now < price.PriceDateTo)
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
            IF @Result IS NULL OR @Result = N'''' BEGIN SELECT 404 AS StatusCode; RETURN; END;
            SELECT 200 AS StatusCode, @Result AS Result;
        END;');
        GRANT EXECUTE ON OBJECT::pricing.SessionQuote TO AEyeWebRuntime;
        INSERT ops.SchemaMigration (MigrationID) VALUES (N'018_RetailTaxQuotes');
    END;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
