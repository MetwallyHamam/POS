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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'007_OrganizationWorkspace')
        THROW 50003, 'Apply migration 007 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'008_RetailCatalog')
    BEGIN
        IF SCHEMA_ID(N'catalog') IS NULL
            EXEC(N'CREATE SCHEMA catalog AUTHORIZATION dbo;');

        CREATE TABLE catalog.Unit (
            UnitID BIGINT IDENTITY CONSTRAINT PK_CatalogUnit PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_CatalogUnit_PublicID DEFAULT NEWID(),
            OrganizationID BIGINT NOT NULL,
            Code NVARCHAR(32) COLLATE Latin1_General_100_CI_AS NOT NULL,
            NameAR NVARCHAR(200) NULL,
            NameEN NVARCHAR(200) NULL,
            IsActive BIT NOT NULL CONSTRAINT DF_CatalogUnit_IsActive DEFAULT 1,
            CONSTRAINT UQ_CatalogUnit_PublicID UNIQUE (PublicID),
            CONSTRAINT UQ_CatalogUnit_Organization_Unit UNIQUE (OrganizationID, UnitID),
            CONSTRAINT UQ_CatalogUnit_Organization_Code UNIQUE (OrganizationID, Code),
            CONSTRAINT CK_CatalogUnit_Code CHECK (LEN(Code) > 0 AND DATALENGTH(Code) = DATALENGTH(TRIM(Code))),
            CONSTRAINT CK_CatalogUnit_Names CHECK (
                COALESCE(LEN(TRIM(NameAR)), 0) > 0 OR COALESCE(LEN(TRIM(NameEN)), 0) > 0
            ),
            CONSTRAINT FK_CatalogUnit_Organization FOREIGN KEY (OrganizationID)
                REFERENCES core.Organization (OrganizationID)
        );

        CREATE TABLE catalog.Item (
            ItemID BIGINT IDENTITY CONSTRAINT PK_CatalogItem PRIMARY KEY,
            PublicID UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_CatalogItem_PublicID DEFAULT NEWID(),
            OrganizationID BIGINT NOT NULL,
            BaseUnitID BIGINT NOT NULL,
            SKU NVARCHAR(64) COLLATE Latin1_General_100_CI_AS NOT NULL,
            NameAR NVARCHAR(200) NULL,
            NameEN NVARCHAR(200) NULL,
            TrackingMode VARCHAR(12) NOT NULL CONSTRAINT DF_CatalogItem_TrackingMode DEFAULT 'None',
            IsActive BIT NOT NULL CONSTRAINT DF_CatalogItem_IsActive DEFAULT 1,
            RowVersion ROWVERSION NOT NULL,
            CONSTRAINT UQ_CatalogItem_PublicID UNIQUE (PublicID),
            CONSTRAINT UQ_CatalogItem_Organization_Item UNIQUE (OrganizationID, ItemID),
            CONSTRAINT UQ_CatalogItem_Organization_SKU UNIQUE (OrganizationID, SKU),
            CONSTRAINT CK_CatalogItem_SKU CHECK (LEN(SKU) > 0 AND DATALENGTH(SKU) = DATALENGTH(TRIM(SKU))),
            CONSTRAINT CK_CatalogItem_Names CHECK (
                COALESCE(LEN(TRIM(NameAR)), 0) > 0 OR COALESCE(LEN(TRIM(NameEN)), 0) > 0
            ),
            CONSTRAINT CK_CatalogItem_TrackingMode CHECK (TrackingMode IN ('None', 'Batch')),
            CONSTRAINT FK_CatalogItem_BaseUnit FOREIGN KEY (OrganizationID, BaseUnitID)
                REFERENCES catalog.Unit (OrganizationID, UnitID)
        );

        CREATE TABLE catalog.ItemUnit (
            ItemUnitID BIGINT IDENTITY CONSTRAINT PK_CatalogItemUnit PRIMARY KEY,
            OrganizationID BIGINT NOT NULL,
            ItemID BIGINT NOT NULL,
            UnitID BIGINT NOT NULL,
            FactorToBase DECIMAL(19,6) NOT NULL,
            CanSell BIT NOT NULL CONSTRAINT DF_CatalogItemUnit_CanSell DEFAULT 1,
            CanPurchase BIT NOT NULL CONSTRAINT DF_CatalogItemUnit_CanPurchase DEFAULT 1,
            IsActive BIT NOT NULL CONSTRAINT DF_CatalogItemUnit_IsActive DEFAULT 1,
            CONSTRAINT UQ_CatalogItemUnit_Organization_ItemUnit UNIQUE (OrganizationID, ItemUnitID),
            CONSTRAINT UQ_CatalogItemUnit_Organization_Item_Unit UNIQUE (OrganizationID, ItemID, UnitID),
            CONSTRAINT CK_CatalogItemUnit_Factor CHECK (FactorToBase > 0),
            CONSTRAINT FK_CatalogItemUnit_Item FOREIGN KEY (OrganizationID, ItemID)
                REFERENCES catalog.Item (OrganizationID, ItemID),
            CONSTRAINT FK_CatalogItemUnit_Unit FOREIGN KEY (OrganizationID, UnitID)
                REFERENCES catalog.Unit (OrganizationID, UnitID)
        );

        CREATE TABLE catalog.Barcode (
            BarcodeID BIGINT IDENTITY CONSTRAINT PK_CatalogBarcode PRIMARY KEY,
            OrganizationID BIGINT NOT NULL,
            ItemUnitID BIGINT NOT NULL,
            BarcodeValue VARCHAR(64) COLLATE Latin1_General_100_BIN2 NOT NULL,
            IsActive BIT NOT NULL CONSTRAINT DF_CatalogBarcode_IsActive DEFAULT 1,
            CONSTRAINT CK_CatalogBarcode_Value CHECK (
                LEN(BarcodeValue) > 0 AND DATALENGTH(BarcodeValue) = DATALENGTH(TRIM(BarcodeValue))
            ),
            CONSTRAINT FK_CatalogBarcode_ItemUnit FOREIGN KEY (OrganizationID, ItemUnitID)
                REFERENCES catalog.ItemUnit (OrganizationID, ItemUnitID)
        );

        CREATE UNIQUE INDEX UX_CatalogBarcode_Organization_ActiveValue
            ON catalog.Barcode (OrganizationID, BarcodeValue)
            INCLUDE (ItemUnitID) WHERE IsActive = 1;

        EXEC(N'CREATE PROCEDURE catalog.CreateItem
            @OrganizationID BIGINT, @BaseUnitID BIGINT, @SKU NVARCHAR(64),
            @NameAR NVARCHAR(200) = NULL, @NameEN NVARCHAR(200) = NULL, @TrackingMode VARCHAR(12) = ''None''
        AS
        BEGIN
            SET NOCOUNT ON;
            SET XACT_ABORT ON;

            DECLARE @ItemID BIGINT;
            BEGIN TRANSACTION;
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

                COMMIT TRANSACTION;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                THROW;
            END CATCH;

            SELECT ItemID, PublicID FROM catalog.Item WHERE ItemID = @ItemID;
        END;');

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'008_RetailCatalog');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;







