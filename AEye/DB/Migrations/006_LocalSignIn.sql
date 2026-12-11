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

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'005_OutboxClaims')
        THROW 50003, 'Apply migration 005 first.', 1;

    IF NOT EXISTS (SELECT 1 FROM ops.SchemaMigration WHERE MigrationID = N'006_LocalSignIn')
    BEGIN
        CREATE TABLE sec.LocalCredential (
            UserAccountID BIGINT NOT NULL CONSTRAINT PK_LocalCredential PRIMARY KEY
                REFERENCES sec.UserAccount(UserAccountID),
            LoginName VARCHAR(100) NOT NULL CONSTRAINT UQ_LocalCredential_LoginName UNIQUE,
            PasswordSalt BINARY(16) NOT NULL,
            PasswordHash BINARY(32) NOT NULL,
            AttemptWindowAtServer DATETIMEOFFSET(3) NULL,
            AttemptCount INT NOT NULL CONSTRAINT DF_LocalCredential_AttemptCount DEFAULT 0
        );

        CREATE TABLE sec.SignInSession (
            TokenHash BINARY(32) NOT NULL CONSTRAINT PK_SignInSession PRIMARY KEY,
            UserAccountID BIGINT NOT NULL REFERENCES sec.UserAccount(UserAccountID),
            CreatedAtServer DATETIMEOFFSET(3) NOT NULL DEFAULT SYSDATETIMEOFFSET(),
            ExpiresAtServer DATETIMEOFFSET(3) NOT NULL,
            RevokedAtServer DATETIMEOFFSET(3) NULL
        );

        CREATE TABLE sec.SignInEvent (
            SignInEventID BIGINT IDENTITY CONSTRAINT PK_SignInEvent PRIMARY KEY,
            UserAccountID BIGINT NOT NULL REFERENCES sec.UserAccount(UserAccountID),
            ActionCode VARCHAR(16) NOT NULL CHECK (ActionCode IN ('sign-in', 'sign-out')),
            OccurredAtServer DATETIMEOFFSET(3) NOT NULL DEFAULT SYSDATETIMEOFFSET()
        );

        EXEC(N'CREATE PROCEDURE sec.BeginLocalSignIn @LoginName VARCHAR(100)
        AS
        BEGIN
            SET NOCOUNT ON;
            DECLARE @Now DATETIMEOFFSET(3) = SYSDATETIMEOFFSET();
            DECLARE @Cutoff DATETIMEOFFSET(3) = DATEADD(MINUTE, -5, @Now);

            UPDATE credential
            SET AttemptCount = CASE WHEN AttemptWindowAtServer IS NULL OR AttemptWindowAtServer <= @Cutoff
                                   THEN 1 ELSE AttemptCount + 1 END,
                AttemptWindowAtServer = CASE WHEN AttemptWindowAtServer IS NULL OR AttemptWindowAtServer <= @Cutoff
                                            THEN @Now ELSE AttemptWindowAtServer END
            OUTPUT inserted.UserAccountID, inserted.PasswordSalt, inserted.PasswordHash
            FROM sec.LocalCredential AS credential
            JOIN sec.UserAccount AS account ON account.UserAccountID = credential.UserAccountID
            WHERE credential.LoginName = @LoginName AND account.IsActive = 1
              AND (AttemptWindowAtServer IS NULL OR AttemptWindowAtServer <= @Cutoff OR AttemptCount < 8);
        END;');

        EXEC(N'CREATE PROCEDURE sec.OpenSignInSession
            @UserAccountID BIGINT, @PasswordHash BINARY(32), @TokenHash BINARY(32)
        AS
        BEGIN
            SET NOCOUNT ON;
            SET XACT_ABORT ON;
            BEGIN TRANSACTION;

            INSERT sec.SignInSession (TokenHash, UserAccountID, ExpiresAtServer)
            SELECT @TokenHash, account.UserAccountID, DATEADD(HOUR, 8, SYSDATETIMEOFFSET())
            FROM sec.UserAccount AS account
            JOIN sec.LocalCredential AS credential ON credential.UserAccountID = account.UserAccountID
            WHERE account.UserAccountID = @UserAccountID AND account.IsActive = 1
              AND credential.PasswordHash = @PasswordHash;

            DECLARE @Opened BIT = IIF(@@ROWCOUNT = 1, 1, 0);
            IF @Opened = 1
                INSERT sec.SignInEvent (UserAccountID, ActionCode) VALUES (@UserAccountID, ''sign-in'');

            COMMIT TRANSACTION;
            SELECT @Opened;
        END;');

        EXEC(N'CREATE PROCEDURE sec.CloseSignInSession @TokenHash BINARY(32)
        AS
        BEGIN
            SET NOCOUNT ON;
            DECLARE @Closed TABLE (UserAccountID BIGINT NOT NULL);

            SET XACT_ABORT ON;
            BEGIN TRANSACTION;
            UPDATE sec.SignInSession
            SET RevokedAtServer = SYSDATETIMEOFFSET()
            OUTPUT inserted.UserAccountID INTO @Closed
            WHERE TokenHash = @TokenHash AND RevokedAtServer IS NULL
              AND ExpiresAtServer > SYSDATETIMEOFFSET();

            INSERT sec.SignInEvent (UserAccountID, ActionCode)
            SELECT UserAccountID, ''sign-out'' FROM @Closed;
            COMMIT TRANSACTION;

            SELECT CAST(IIF(EXISTS (SELECT 1 FROM @Closed), 1, 0) AS BIT);
        END;');

        EXEC(N'CREATE PROCEDURE sec.ListSessionOrganizations @TokenHash BINARY(32)
        AS
        BEGIN
            SET NOCOUNT ON;

            SELECT DISTINCT account.UserAccountID, organization.PublicID, organization.DisplayName
            FROM sec.SignInSession AS session
            JOIN sec.UserAccount AS account ON account.UserAccountID = session.UserAccountID
            LEFT JOIN sec.UserRoleScope AS scope ON scope.UserAccountID = account.UserAccountID
            LEFT JOIN core.Organization AS organization ON organization.OrganizationID = scope.OrganizationID
            WHERE session.TokenHash = @TokenHash AND session.RevokedAtServer IS NULL
              AND session.ExpiresAtServer > SYSDATETIMEOFFSET() AND account.IsActive = 1
            ORDER BY organization.DisplayName, organization.PublicID;
        END;');

        IF DATABASE_PRINCIPAL_ID(N'AEyeWebRuntime') IS NULL
            CREATE ROLE AEyeWebRuntime AUTHORIZATION dbo;

        GRANT EXECUTE ON OBJECT::sec.BeginLocalSignIn TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::sec.OpenSignInSession TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::sec.CloseSignInSession TO AEyeWebRuntime;
        GRANT EXECUTE ON OBJECT::sec.ListSessionOrganizations TO AEyeWebRuntime;

        INSERT ops.SchemaMigration (MigrationID) VALUES (N'006_LocalSignIn');
    END;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;





