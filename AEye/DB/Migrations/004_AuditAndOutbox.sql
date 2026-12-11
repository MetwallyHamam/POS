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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'003_ServerLocalTime')
        THROW 50003, 'Apply migration 003 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'004_AuditAndOutbox')
    BEGIN
        IF SCHEMA_ID(N'audit') IS NULL
            EXEC(N'CREATE SCHEMA audit AUTHORIZATION dbo;');

        IF SCHEMA_ID(N'integ') IS NULL
            EXEC(N'CREATE SCHEMA integ AUTHORIZATION dbo;');

        CREATE TABLE audit.AuditEvent (
            AuditEventID BIGINT IDENTITY CONSTRAINT PK_AuditEvent PRIMARY KEY,
            OrganizationID BIGINT NOT NULL,
            BranchID BIGINT NULL,
            ActorUserAccountID BIGINT NULL,
            ActionCode VARCHAR(100) NOT NULL,
            TargetPublicID UNIQUEIDENTIFIER NULL,
            CorrelationID UNIQUEIDENTIFIER NOT NULL,
            Succeeded BIT NOT NULL,
            Reason NVARCHAR(400) NULL,
            RedactedChanges NVARCHAR(MAX) NULL,
            OccurredAtServer DATETIMEOFFSET(3) NOT NULL
                CONSTRAINT DF_AuditEvent_OccurredAtServer DEFAULT SYSDATETIMEOFFSET(),
            CONSTRAINT CK_AuditEvent_RedactedChanges CHECK (RedactedChanges IS NULL OR ISJSON(RedactedChanges) = 1),
            CONSTRAINT FK_AuditEvent_Organization FOREIGN KEY (OrganizationID)
                REFERENCES core.Organization (OrganizationID),
            CONSTRAINT FK_AuditEvent_Organization_Branch FOREIGN KEY (OrganizationID, BranchID)
                REFERENCES core.Branch (OrganizationID, BranchID),
            CONSTRAINT FK_AuditEvent_Actor FOREIGN KEY (ActorUserAccountID)
                REFERENCES sec.UserAccount (UserAccountID)
        );

        CREATE INDEX IX_AuditEvent_Organization_OccurredAt
            ON audit.AuditEvent (OrganizationID, OccurredAtServer, AuditEventID);

        CREATE TABLE integ.OutboxMessage (
            OutboxMessageID BIGINT IDENTITY CONSTRAINT PK_OutboxMessage PRIMARY KEY,
            OrganizationID BIGINT NOT NULL,
            BranchID BIGINT NULL,
            EventID UNIQUEIDENTIFIER NOT NULL,
            EventType VARCHAR(100) NOT NULL,
            PayloadVersion SMALLINT NOT NULL,
            Payload NVARCHAR(MAX) NOT NULL,
            CorrelationID UNIQUEIDENTIFIER NOT NULL,
            CreatedAtServer DATETIMEOFFSET(3) NOT NULL
                CONSTRAINT DF_OutboxMessage_CreatedAtServer DEFAULT SYSDATETIMEOFFSET(),
            NextAttemptAtServer DATETIMEOFFSET(3) NOT NULL
                CONSTRAINT DF_OutboxMessage_NextAttemptAtServer DEFAULT SYSDATETIMEOFFSET(),
            AttemptCount INT NOT NULL CONSTRAINT DF_OutboxMessage_AttemptCount DEFAULT 0,
            Status VARCHAR(12) NOT NULL CONSTRAINT DF_OutboxMessage_Status DEFAULT 'Pending',
            CONSTRAINT UQ_OutboxMessage_Organization_Event UNIQUE (OrganizationID, EventID),
            CONSTRAINT CK_OutboxMessage_Payload CHECK (ISJSON(Payload) = 1),
            CONSTRAINT CK_OutboxMessage_PayloadVersion CHECK (PayloadVersion > 0),
            CONSTRAINT CK_OutboxMessage_AttemptCount CHECK (AttemptCount >= 0),
            CONSTRAINT CK_OutboxMessage_Status CHECK (Status IN ('Pending', 'InProgress', 'Completed', 'Review')),
            CONSTRAINT FK_OutboxMessage_Organization FOREIGN KEY (OrganizationID)
                REFERENCES core.Organization (OrganizationID),
            CONSTRAINT FK_OutboxMessage_Organization_Branch FOREIGN KEY (OrganizationID, BranchID)
                REFERENCES core.Branch (OrganizationID, BranchID)
        );

        CREATE INDEX IX_OutboxMessage_Pending
            ON integ.OutboxMessage (NextAttemptAtServer, OutboxMessageID)
            WHERE Status = 'Pending';

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'004_AuditAndOutbox');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;



