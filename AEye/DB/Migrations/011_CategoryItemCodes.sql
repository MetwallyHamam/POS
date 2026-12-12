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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'010_CatalogCategories')
        THROW 50003, 'Apply migration 010 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'011_CategoryItemCodes')
    BEGIN
        ALTER TABLE catalog.Category ADD
            ItemCodeDigits TINYINT NOT NULL CONSTRAINT DF_CatalogCategory_ItemCodeDigits DEFAULT 8,
            LastItemNumber BIGINT NOT NULL CONSTRAINT DF_CatalogCategory_LastItemNumber DEFAULT 0,
            CONSTRAINT CK_CatalogCategory_ItemCodeDigits CHECK (ItemCodeDigits BETWEEN 1 AND 18),
            CONSTRAINT CK_CatalogCategory_LastItemNumber CHECK (LastItemNumber BETWEEN 0 AND 999999999999999999);

        EXEC(N'ALTER PROCEDURE catalog.CreateSessionItem
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @BaseUnitPublicID UNIQUEIDENTIFIER, @SKU NVARCHAR(64), @NameAR NVARCHAR(200),
            @NameEN NVARCHAR(200), @TrackingMode VARCHAR(12), @RequestID UNIQUEIDENTIFIER,
            @RequestHash BINARY(32), @CorrelationID UNIQUEIDENTIFIER,
            @CategoryPublicID UNIQUEIDENTIFIER = NULL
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
                        SELECT 201 AS StatusCode, @ItemPublicID AS ItemPublicID, SKU
                        FROM catalog.Item WHERE OrganizationID = @OrganizationID AND PublicID = @ItemPublicID;
                    ELSE
                        SELECT 409 AS StatusCode, ''idempotency_conflict'' AS ErrorCode;
                    RETURN;
                END;

                DECLARE @BaseUnitID BIGINT = (
                    SELECT UnitID FROM catalog.Unit
                    WHERE OrganizationID = @OrganizationID AND PublicID = @BaseUnitPublicID
                );
                DECLARE @CategoryID BIGINT, @Prefix NVARCHAR(64), @Digits TINYINT, @Number BIGINT;
                SELECT @CategoryID = CategoryID, @Prefix = Code, @Digits = ItemCodeDigits, @Number = LastItemNumber
                FROM catalog.Category WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND PublicID = @CategoryPublicID;

                IF @CategoryID IS NULL
                    THROW 50402, ''Select a category in this organization.'', 1;

                IF @SKU IS NULL
                BEGIN
                    IF DATALENGTH(@Prefix) / 2 + @Digits > 64
                        THROW 50403, ''The generated item code exceeds the maximum length.'', 1;
                    WHILE 1 = 1
                    BEGIN
                        SET @Number += 1;
                        DECLARE @Suffix VARCHAR(18) = CONVERT(VARCHAR(18), @Number);
                        IF @Number >= POWER(CONVERT(BIGINT, 10), @Digits)
                            THROW 50404, ''The category has used all item codes for its configured width.'', 1;

                        SET @SKU = @Prefix + REPLICATE(''0'', @Digits - LEN(@Suffix)) + @Suffix;
                        IF NOT EXISTS (
                            SELECT 1 FROM catalog.Item WITH (UPDLOCK, HOLDLOCK)
                            WHERE OrganizationID = @OrganizationID AND SKU = @SKU
                        )
                            BREAK;
                    END;

                    UPDATE catalog.Category SET LastItemNumber = @Number WHERE CategoryID = @CategoryID;
                END;

                EXEC catalog.CreateItem @OrganizationID, @BaseUnitID, @SKU, @NameAR, @NameEN, @TrackingMode,
                    @ItemPublicID OUTPUT, @ReturnResult = 0;

                INSERT catalog.ItemCategory (OrganizationID, ItemID, CategoryID)
                SELECT @OrganizationID, ItemID, @CategoryID
                FROM catalog.Item WHERE OrganizationID = @OrganizationID AND PublicID = @ItemPublicID;

                INSERT catalog.ItemCreateRequest (OrganizationID, UserAccountID, RequestID, RequestHash, ItemPublicID)
                VALUES (@OrganizationID, @Actor, @RequestID, @RequestHash, @ItemPublicID);

                INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode, TargetPublicID, CorrelationID, Succeeded)
                VALUES (@OrganizationID, @Actor, ''catalog.item.create'', @ItemPublicID, @CorrelationID, 1);

                COMMIT TRANSACTION;
                SELECT 201 AS StatusCode, @ItemPublicID AS ItemPublicID, @SKU AS SKU;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                IF ERROR_NUMBER() = 50401
                    SELECT 400 AS StatusCode, ''invalid_base_unit'' AS ErrorCode;
                ELSE IF ERROR_NUMBER() = 50402
                    SELECT 400 AS StatusCode, ''invalid_category'' AS ErrorCode;
                ELSE IF ERROR_NUMBER() = 50403
                    SELECT 409 AS StatusCode, ''item_code_too_long'' AS ErrorCode;
                ELSE IF ERROR_NUMBER() = 50404
                    SELECT 409 AS StatusCode, ''item_code_exhausted'' AS ErrorCode;
                ELSE IF ERROR_NUMBER() = 2627 AND ERROR_MESSAGE() LIKE ''%UQ_CatalogItem_Organization_SKU%''
                    SELECT 409 AS StatusCode, ''duplicate_sku'' AS ErrorCode;
                ELSE
                    THROW;
            END CATCH;
        END;');

        EXEC(N'ALTER PROCEDURE catalog.ListSessionCategories
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @ItemPublicID UNIQUEIDENTIFIER = NULL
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
            DECLARE @ItemID BIGINT = (
                SELECT ItemID FROM catalog.Item
                WHERE OrganizationID = @OrganizationID AND PublicID = @ItemPublicID
            );
            IF @ItemPublicID IS NOT NULL AND @ItemID IS NULL
            BEGIN
                SELECT 404 AS StatusCode;
                RETURN;
            END;

            SELECT 200 AS StatusCode, (
                SELECT category.PublicID AS id, category.Code AS code,
                    category.NameAR AS name_ar, category.NameEN AS name_en,
                    category.ItemCodeDigits AS item_code_digits
                FROM catalog.Category AS category
                WHERE category.OrganizationID = @OrganizationID
                  AND (@ItemID IS NULL OR EXISTS (
                    SELECT 1 FROM catalog.ItemCategory AS link
                    WHERE link.OrganizationID = @OrganizationID
                      AND link.ItemID = @ItemID AND link.CategoryID = category.CategoryID
                  ))
                ORDER BY category.Code
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ) AS Categories;
        END;');

        EXEC(N'CREATE PROCEDURE catalog.SetSessionCategoryDigits
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @CategoryPublicID UNIQUEIDENTIFIER, @Digits TINYINT, @CorrelationID UNIQUEIDENTIFIER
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

            IF @Digits IS NULL OR @Digits NOT BETWEEN 1 AND 18
            BEGIN
                SELECT 400 AS StatusCode;
                RETURN;
            END;

            BEGIN TRY
                BEGIN TRANSACTION;
                DECLARE @Code NVARCHAR(64), @ExistingDigits TINYINT;
                SELECT @Code = Code, @ExistingDigits = ItemCodeDigits
                FROM catalog.Category WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND PublicID = @CategoryPublicID;

                IF @Code IS NULL
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT 404 AS StatusCode;
                    RETURN;
                END;

                IF DATALENGTH(@Code) / 2 + @Digits > 64
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT 400 AS StatusCode;
                    RETURN;
                END;

                IF @ExistingDigits <> @Digits
                BEGIN
                    UPDATE catalog.Category SET ItemCodeDigits = @Digits
                    WHERE OrganizationID = @OrganizationID AND PublicID = @CategoryPublicID;

                    INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode,
                        TargetPublicID, CorrelationID, Succeeded, RedactedChanges)
                    VALUES (@OrganizationID, @Actor, ''catalog.category.item_code_digits.set'',
                        @CategoryPublicID, @CorrelationID, 1,
                        JSON_MODIFY(N''{}'', ''$.item_code_digits'', @Digits));
                END;

                COMMIT TRANSACTION;
                SELECT 200 AS StatusCode;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;
        END;');

        EXEC(N'CREATE PROCEDURE catalog.SessionUnits
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @Code NVARCHAR(32) = NULL, @NameAR NVARCHAR(200) = NULL,
            @NameEN NVARCHAR(200) = NULL, @CorrelationID UNIQUEIDENTIFIER = NULL
        AS
        BEGIN
            SET NOCOUNT ON;
            SET XACT_ABORT ON;
            DECLARE @Permission VARCHAR(100) = IIF(@Code IS NULL, ''catalog.read'', ''catalog.item.manage'');
            DECLARE @Actor BIGINT = sec.CatalogSessionActor(@TokenHash);
            DECLARE @OrganizationID BIGINT = (
                SELECT OrganizationID FROM core.Organization WHERE PublicID = @OrganizationPublicID
            );
            IF @Actor IS NULL
            BEGIN
                SELECT 401 AS StatusCode;
                RETURN;
            END;
            IF sec.HasPermission(@Actor, @Permission, @OrganizationID, NULL, NULL) = 0
            BEGIN
                SELECT 403 AS StatusCode;
                RETURN;
            END;

            IF @Code IS NULL
            BEGIN
                SELECT 200 AS StatusCode, (
                    SELECT PublicID AS id, Code AS code, NameAR AS name_ar, NameEN AS name_en
                    FROM catalog.Unit WHERE OrganizationID = @OrganizationID AND IsActive = 1
                    ORDER BY Code FOR JSON PATH, INCLUDE_NULL_VALUES
                ) AS Units;
                RETURN;
            END;

            BEGIN TRY
                BEGIN TRANSACTION;
                DECLARE @PublicID UNIQUEIDENTIFIER, @ExistingAR NVARCHAR(200), @ExistingEN NVARCHAR(200), @Active BIT;
                SELECT @PublicID = PublicID, @ExistingAR = NameAR, @ExistingEN = NameEN, @Active = IsActive
                FROM catalog.Unit WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND Code = @Code;

                IF @PublicID IS NOT NULL
                BEGIN
                    COMMIT TRANSACTION;
                    IF @Active = 1 AND EXISTS (
                        SELECT @NameAR COLLATE Latin1_General_100_BIN2, @NameEN COLLATE Latin1_General_100_BIN2
                        INTERSECT SELECT @ExistingAR, @ExistingEN
                    )
                        SELECT 200 AS StatusCode, @PublicID AS PublicID;
                    ELSE
                        SELECT 409 AS StatusCode;
                    RETURN;
                END;

                SET @PublicID = NEWID();
                INSERT catalog.Unit (PublicID, OrganizationID, Code, NameAR, NameEN)
                VALUES (@PublicID, @OrganizationID, @Code, @NameAR, @NameEN);
                INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode, TargetPublicID, CorrelationID, Succeeded)
                VALUES (@OrganizationID, @Actor, ''catalog.unit.create'', @PublicID, @CorrelationID, 1);
                COMMIT TRANSACTION;
                SELECT 201 AS StatusCode, @PublicID AS PublicID;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;
        END;');

        GRANT EXECUTE ON OBJECT::catalog.SetSessionCategoryDigits TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::catalog.SessionUnits TO AEyeWebRuntime;

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'011_CategoryItemCodes');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

