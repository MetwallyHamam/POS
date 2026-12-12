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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'009_CatalogApi')
        THROW 50003, 'Apply migration 009 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'010_CatalogCategories')
    BEGIN
        CREATE TABLE catalog.Category (
            CategoryID BIGINT IDENTITY CONSTRAINT PK_CatalogCategory PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_CatalogCategory_PublicID DEFAULT NEWID(),
            OrganizationID BIGINT NOT NULL REFERENCES core.Organization (OrganizationID),
            Code NVARCHAR(64) COLLATE Latin1_General_100_CI_AS NOT NULL,
            NameAR NVARCHAR(200) NULL,
            NameEN NVARCHAR(200) NULL,
            CONSTRAINT UQ_CatalogCategory_PublicID UNIQUE (PublicID),
            CONSTRAINT UQ_CatalogCategory_Organization_Category UNIQUE (OrganizationID, CategoryID),
            CONSTRAINT UQ_CatalogCategory_Organization_Code UNIQUE (OrganizationID, Code),
            CONSTRAINT CK_CatalogCategory_Code CHECK (LEN(Code) > 0 AND DATALENGTH(Code) = DATALENGTH(TRIM(Code))),
            CONSTRAINT CK_CatalogCategory_Names CHECK (
                COALESCE(LEN(TRIM(NameAR)), 0) > 0 OR COALESCE(LEN(TRIM(NameEN)), 0) > 0
            )
        );

        CREATE TABLE catalog.ItemCategory (
            OrganizationID BIGINT NOT NULL,
            ItemID BIGINT NOT NULL,
            CategoryID BIGINT NOT NULL,
            CONSTRAINT PK_CatalogItemCategory PRIMARY KEY (OrganizationID, ItemID, CategoryID),
            CONSTRAINT FK_CatalogItemCategory_Item FOREIGN KEY (OrganizationID, ItemID)
                REFERENCES catalog.Item (OrganizationID, ItemID),
            CONSTRAINT FK_CatalogItemCategory_Category FOREIGN KEY (OrganizationID, CategoryID)
                REFERENCES catalog.Category (OrganizationID, CategoryID)
        );

        CREATE INDEX IX_CatalogItemCategory_Category
            ON catalog.ItemCategory (OrganizationID, CategoryID, ItemID);

        EXEC(N'CREATE PROCEDURE catalog.ListSessionCategories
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
                    category.NameAR AS name_ar, category.NameEN AS name_en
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

        EXEC(N'CREATE PROCEDURE catalog.CreateSessionCategory
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @Code NVARCHAR(64), @NameAR NVARCHAR(200), @NameEN NVARCHAR(200),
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
                DECLARE @CategoryPublicID UNIQUEIDENTIFIER, @ExistingAR NVARCHAR(200), @ExistingEN NVARCHAR(200);
                SELECT @CategoryPublicID = PublicID, @ExistingAR = NameAR, @ExistingEN = NameEN
                FROM catalog.Category WITH (UPDLOCK, HOLDLOCK)
                WHERE OrganizationID = @OrganizationID AND Code = @Code;

                IF @CategoryPublicID IS NOT NULL
                BEGIN
                    COMMIT TRANSACTION;
                    IF EXISTS (SELECT @NameAR COLLATE Latin1_General_100_BIN2, @NameEN COLLATE Latin1_General_100_BIN2
                               INTERSECT SELECT @ExistingAR, @ExistingEN)
                        SELECT 200 AS StatusCode, @CategoryPublicID AS CategoryPublicID;
                    ELSE
                        SELECT 409 AS StatusCode;
                    RETURN;
                END;

                SET @CategoryPublicID = NEWID();
                INSERT catalog.Category (PublicID, OrganizationID, Code, NameAR, NameEN)
                VALUES (@CategoryPublicID, @OrganizationID, @Code, @NameAR, @NameEN);

                INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode, TargetPublicID, CorrelationID, Succeeded)
                VALUES (@OrganizationID, @Actor, ''catalog.category.create'', @CategoryPublicID, @CorrelationID, 1);
                COMMIT TRANSACTION;
                SELECT 201 AS StatusCode, @CategoryPublicID AS CategoryPublicID;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;
        END;');

        EXEC(N'CREATE PROCEDURE catalog.SetSessionItemCategories
            @TokenHash BINARY(32), @OrganizationPublicID UNIQUEIDENTIFIER,
            @ItemPublicID UNIQUEIDENTIFIER, @CategoryPublicIDs NVARCHAR(MAX),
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
                DECLARE @ItemID BIGINT = (
                    SELECT ItemID FROM catalog.Item WITH (UPDLOCK, HOLDLOCK)
                    WHERE OrganizationID = @OrganizationID AND PublicID = @ItemPublicID
                );
                IF @ItemID IS NULL
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT 404 AS StatusCode;
                    RETURN;
                END;

                DECLARE @Requested TABLE (CategoryID BIGINT PRIMARY KEY);
                INSERT @Requested (CategoryID)
                SELECT DISTINCT category.CategoryID
                FROM OPENJSON(@CategoryPublicIDs) AS request
                JOIN catalog.Category AS category ON category.OrganizationID = @OrganizationID
                    AND category.PublicID = TRY_CONVERT(UNIQUEIDENTIFIER, request.value);

                IF @@ROWCOUNT <> (SELECT COUNT(*) FROM OPENJSON(@CategoryPublicIDs))
                BEGIN
                    ROLLBACK TRANSACTION;
                    SELECT 400 AS StatusCode;
                    RETURN;
                END;

                DECLARE @Changes INT;
                DELETE link
                FROM catalog.ItemCategory AS link
                WHERE link.OrganizationID = @OrganizationID AND link.ItemID = @ItemID
                  AND NOT EXISTS (SELECT 1 FROM @Requested AS request WHERE request.CategoryID = link.CategoryID);
                SET @Changes = @@ROWCOUNT;

                INSERT catalog.ItemCategory (OrganizationID, ItemID, CategoryID)
                SELECT @OrganizationID, @ItemID, request.CategoryID
                FROM @Requested AS request
                WHERE NOT EXISTS (
                    SELECT 1 FROM catalog.ItemCategory AS link
                    WHERE link.OrganizationID = @OrganizationID AND link.ItemID = @ItemID
                      AND link.CategoryID = request.CategoryID
                );
                SET @Changes += @@ROWCOUNT;

                IF @Changes > 0
                    INSERT audit.AuditEvent (OrganizationID, ActorUserAccountID, ActionCode,
                        TargetPublicID, CorrelationID, Succeeded, RedactedChanges)
                    VALUES (@OrganizationID, @Actor, ''catalog.item.categories.set'',
                        @ItemPublicID, @CorrelationID, 1, JSON_MODIFY(N''{}'', ''$.category_ids'', JSON_QUERY(@CategoryPublicIDs)));

                COMMIT TRANSACTION;
                SELECT 200 AS StatusCode;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;
        END;');

        GRANT EXECUTE ON OBJECT::catalog.ListSessionCategories TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::catalog.CreateSessionCategory TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::catalog.SetSessionItemCategories TO AEyeWebRuntime;

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'010_CatalogCategories');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

