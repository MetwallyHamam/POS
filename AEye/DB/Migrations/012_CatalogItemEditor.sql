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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'011_CategoryItemCodes')
        THROW 50003, 'Apply migration 011 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'012_CatalogItemEditor')
    BEGIN
        EXEC(N'CREATE PROCEDURE catalog.ListSessionItems
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @AfterPublicID UNIQUEIDENTIFIER = NULL, @Search NVARCHAR(200) = NULL
        AS
        BEGIN
            SET NOCOUNT ON;
            DECLARE @Actor BIGINT = sec.CatalogSessionActor(@TokenHash);
            DECLARE @OrganizationID BIGINT = (
                SELECT OrganizationID FROM core.Organization WHERE PublicID = @OrganizationPublicID
            );

            IF @Actor IS NULL
            BEGIN
                SELECT 401 AS StatusCode;
                RETURN;
            END;
            IF sec.HasPermission(@Actor, ''catalog.read'', @OrganizationID, NULL, NULL) = 0
            BEGIN
                SELECT 403 AS StatusCode;
                RETURN;
            END;

            DECLARE @AfterItemID BIGINT = 0;
            IF @AfterPublicID IS NOT NULL
                SET @AfterItemID = (SELECT ItemID FROM catalog.Item
                    WHERE OrganizationID = @OrganizationID AND PublicID = @AfterPublicID);

            IF @AfterItemID IS NULL
            BEGIN
                SELECT 400 AS StatusCode;
                RETURN;
            END;

            DECLARE @Pattern NVARCHAR(402) = N''%'' +
                REPLACE(REPLACE(REPLACE(REPLACE(@Search, N''~'', N''~~''), N''%'', N''~%''), N''_'', N''~_''), N''['', N''~['') + N''%'';

            SELECT 200 AS StatusCode, (
                SELECT TOP (51) item.PublicID AS id, item.SKU AS sku, item.NameAR AS name_ar,
                    item.NameEN AS name_en, item.TrackingMode AS tracking_mode,
                    item.IsActive AS is_active, CONVERT(VARCHAR(16), CONVERT(BINARY(8), item.RowVersion), 2) AS version,
                    unit.PublicID AS base_unit_id, unit.Code AS base_unit_code
                FROM catalog.Item AS item
                JOIN catalog.Unit AS unit ON unit.OrganizationID = item.OrganizationID
                    AND unit.UnitID = item.BaseUnitID
                WHERE item.OrganizationID = @OrganizationID AND item.ItemID > @AfterItemID
                  AND (@Pattern IS NULL OR item.SKU LIKE @Pattern ESCAPE N''~''
                    OR item.NameAR LIKE @Pattern ESCAPE N''~'' OR item.NameEN LIKE @Pattern ESCAPE N''~'')
                ORDER BY item.ItemID
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ) AS Items;
        END;');

        EXEC(N'CREATE PROCEDURE catalog.UpdateSessionItem
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER, @ItemPublicID UNIQUEIDENTIFIER,
            @Version BINARY(8), @NameAR NVARCHAR(200), @NameEN NVARCHAR(200), @IsActive BIT,
            @CorrelationID UNIQUEIDENTIFIER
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
                DECLARE @ItemID BIGINT, @CurrentVersion BINARY(8), @CurrentAR NVARCHAR(200),
                    @CurrentEN NVARCHAR(200), @CurrentlyActive BIT;
                SELECT @ItemID = ItemID, @CurrentVersion = RowVersion, @CurrentAR = NameAR,
                    @CurrentEN = NameEN, @CurrentlyActive = IsActive
                FROM catalog.Item WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND PublicID = @ItemPublicID;

                IF @ItemID IS NULL OR @CurrentVersion <> @Version
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT IIF(@ItemID IS NULL, 404, 409) AS StatusCode;
                    RETURN;
                END;

                IF NOT EXISTS (
                    SELECT @NameAR COLLATE Latin1_General_100_BIN2, @NameEN COLLATE Latin1_General_100_BIN2, @IsActive
                    INTERSECT SELECT @CurrentAR, @CurrentEN, @CurrentlyActive
                )
                BEGIN
                    UPDATE catalog.Item SET NameAR = @NameAR, NameEN = @NameEN, IsActive = @IsActive
                    WHERE ItemID = @ItemID;
                    SELECT @CurrentVersion = RowVersion FROM catalog.Item WHERE ItemID = @ItemID;
                    INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode,
                        TargetPublicID, CorrelationID, Succeeded, RedactedChanges)
                    VALUES (@OrganizationID, @Actor, ''catalog.item.update'', @ItemPublicID, @CorrelationID, 1,
                        JSON_MODIFY(N''{}'', ''$.is_active'', @IsActive));
                END;

                COMMIT TRANSACTION;
                SELECT 200 AS StatusCode, CONVERT(VARCHAR(16), @CurrentVersion, 2) AS Version;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;
        END;');

        GRANT EXECUTE ON OBJECT::catalog.ListSessionItems TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::catalog.UpdateSessionItem TO AEyeWebRuntime;
        INSERT ops.SchemaMigration (MigrationID) VALUES (N'012_CatalogItemEditor');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

