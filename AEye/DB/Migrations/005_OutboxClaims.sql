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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'004_AuditAndOutbox')
        THROW 50003, 'Apply migration 004 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'005_OutboxClaims')
    BEGIN
        ALTER TABLE integ.OutboxMessage ADD
            ClaimToken UNIQUEIDENTIFIER NULL,
            ClaimExpiresAtServer DATETIMEOFFSET(3) NULL;

        EXEC(N'ALTER TABLE integ.OutboxMessage ADD CONSTRAINT CK_OutboxMessage_Claim
            CHECK ((Status = ''InProgress'' AND ClaimToken IS NOT NULL AND ClaimExpiresAtServer IS NOT NULL)
                OR (Status <> ''InProgress'' AND ClaimToken IS NULL AND ClaimExpiresAtServer IS NULL));');

        EXEC(N'CREATE INDEX IX_OutboxMessage_ClaimExpiration
            ON integ.OutboxMessage (ClaimExpiresAtServer, OutboxMessageID)
            WHERE Status = ''InProgress'';');

        EXEC(N'CREATE PROCEDURE integ.ClaimOutboxMessage @LeaseSeconds INT
        AS
        BEGIN
            SET NOCOUNT ON;

            IF @LeaseSeconds IS NULL OR @LeaseSeconds NOT BETWEEN 1 AND 3600
                THROW 50201, ''Lease duration must be between 1 and 3600 seconds.'', 1;

            DECLARE @Now DATETIMEOFFSET(3) = SYSDATETIMEOFFSET();
            DECLARE @Token UNIQUEIDENTIFIER = NEWID();

            ;WITH Candidate AS (
                SELECT TOP (1) *
                FROM integ.OutboxMessage WITH (UPDLOCK, READPAST, READCOMMITTEDLOCK)
                WHERE Status = ''Pending'' AND NextAttemptAtServer <= @Now
                ORDER BY NextAttemptAtServer, OutboxMessageID
            )
            UPDATE Candidate
            SET Status = ''InProgress'', ClaimToken = @Token,
                ClaimExpiresAtServer = DATEADD(SECOND, @LeaseSeconds, @Now),
                AttemptCount = AttemptCount + 1
            OUTPUT inserted.OutboxMessageID, inserted.OrganizationID, inserted.BranchID,
                   inserted.EventID, inserted.EventType, inserted.PayloadVersion, inserted.Payload,
                   inserted.CorrelationID, inserted.ClaimToken, inserted.ClaimExpiresAtServer,
                   inserted.AttemptCount;
        END;');

        EXEC(N'CREATE PROCEDURE integ.ResolveOutboxClaim
            @OutboxMessageID BIGINT,
            @ClaimToken UNIQUEIDENTIFIER,
            @Outcome VARCHAR(12),
            @RetryDelaySeconds INT = NULL
        AS
        BEGIN
            SET NOCOUNT ON;

            IF @Outcome IS NULL OR @Outcome NOT IN (''Completed'', ''Review'', ''Retry'')
                THROW 50202, ''Invalid outbox outcome.'', 1;

            IF (@Outcome = ''Retry'' AND (@RetryDelaySeconds IS NULL OR @RetryDelaySeconds NOT BETWEEN 1 AND 86400))
                OR (@Outcome <> ''Retry'' AND @RetryDelaySeconds IS NOT NULL)
                THROW 50203, ''Supply a retry delay only for confirmed retryable outcomes.'', 1;

            UPDATE integ.OutboxMessage
            SET Status = CASE WHEN @Outcome = ''Retry'' THEN ''Pending'' ELSE @Outcome END,
                NextAttemptAtServer = CASE WHEN @Outcome = ''Retry''
                    THEN DATEADD(SECOND, @RetryDelaySeconds, SYSDATETIMEOFFSET()) ELSE NextAttemptAtServer END,
                ClaimToken = NULL, ClaimExpiresAtServer = NULL
            WHERE OutboxMessageID = @OutboxMessageID AND ClaimToken = @ClaimToken
                AND Status = ''InProgress'' AND ClaimExpiresAtServer > SYSDATETIMEOFFSET();

            IF @@ROWCOUNT <> 1
                THROW 50204, ''The outbox claim is missing or expired.'', 1;
        END;');

        EXEC(N'CREATE PROCEDURE integ.ReviewExpiredOutboxClaims
        AS
        BEGIN
            SET NOCOUNT ON;

            UPDATE TOP (100) integ.OutboxMessage WITH (READPAST, READCOMMITTEDLOCK)
            SET Status = ''Review'', ClaimToken = NULL, ClaimExpiresAtServer = NULL
            WHERE Status = ''InProgress'' AND ClaimExpiresAtServer <= SYSDATETIMEOFFSET();

            SELECT @@ROWCOUNT AS MovedToReview;
        END;');

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'005_OutboxClaims');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;




