[CmdletBinding(DefaultParameterSetName = 'ExistingOrganization')]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$')]
    [string] $Login,

    [Parameter(Mandatory)]
    [ValidateLength(1, 200)]
    [string] $DisplayName,

    [Parameter(Mandatory, ParameterSetName = 'ExistingOrganization')]
    [guid] $OrganizationID,

    [Parameter(Mandatory, ParameterSetName = 'NewOrganization')]
    [ValidateLength(1, 200)]
    [string] $NewOrganizationName,

    [securestring] $Password,
    [PSCredential] $SqlCredential,
    [switch] $TrustServerCertificate
)

$ErrorActionPreference = 'Stop'
if (-not $Password) {
    $Password = Read-Host "Set the local password for $Login" -AsSecureString
}

$passwordBytes = [Text.Encoding]::UTF8.GetBytes([Net.NetworkCredential]::new('', $Password).Password)
try {
    if ($Password.Length -lt 15 -or $passwordBytes.Length -gt 1024) {
        throw 'Use a password with at least 15 characters and up to 1024 UTF-8 bytes.'
    }

    $salt = [Security.Cryptography.RandomNumberGenerator]::GetBytes(16)
    $digest = [Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2(
        $passwordBytes, $salt, 600000, [Security.Cryptography.HashAlgorithmName]::SHA256, 32
    )
} finally {
    [Array]::Clear($passwordBytes, 0, $passwordBytes.Length)
}

$options = [System.Data.SqlClient.SqlConnectionStringBuilder]::new()
$options['Data Source'] = 'localhost'
$options['Initial Catalog'] = 'AEye'
$options['Integrated Security'] = -not $SqlCredential
$options['Encrypt'] = $true
$options['TrustServerCertificate'] = [bool] $TrustServerCertificate
$connection = [System.Data.SqlClient.SqlConnection]::new($options.ConnectionString)
if ($SqlCredential) {
    $databasePassword = $SqlCredential.Password.Copy()
    $databasePassword.MakeReadOnly()
    $connection.Credential = [System.Data.SqlClient.SqlCredential]::new($SqlCredential.UserName, $databasePassword)
}

try {
    $connection.Open()
    $command = $connection.CreateCommand()
    try {
        $command.CommandText = @"
SET XACT_ABORT ON;
BEGIN TRANSACTION;
DECLARE @InternalOrg BIGINT, @User BIGINT, @Role BIGINT;
IF @OrganizationID IS NOT NULL
    SELECT @InternalOrg = OrganizationID FROM core.Organization WHERE PublicID = @OrganizationID;
ELSE
BEGIN
    INSERT core.Organization (DisplayName) VALUES (@NewOrganization);
    SET @InternalOrg = SCOPE_IDENTITY();
END;
IF @InternalOrg IS NULL
    THROW 50301, 'Organization not found.', 1;
DECLARE @LockResult INT, @LockName NVARCHAR(100) = CONCAT(N'AEye.LocalOperator.', @InternalOrg);
EXEC @LockResult = sys.sp_getapplock @Resource=@LockName, @LockMode=N'Exclusive',
    @LockOwner=N'Transaction', @LockTimeout=10000;
IF @LockResult < 0
    THROW 50302, 'Operator provisioning lock unavailable.', 1;
SELECT @Role = AccessRoleID FROM sec.AccessRole WHERE OrganizationID = @InternalOrg AND RoleName = N'Local Operator';
IF @Role IS NULL
BEGIN
    INSERT sec.AccessRole (OrganizationID, RoleName) VALUES (@InternalOrg, N'Local Operator');
    SET @Role = SCOPE_IDENTITY();
END;
INSERT sec.UserAccount (DisplayName) VALUES (@DisplayName);
SET @User = SCOPE_IDENTITY();
INSERT sec.LocalCredential (UserAccountID, LoginName, PasswordSalt, PasswordHash)
VALUES (@User, @Login, @Salt, @Digest);
INSERT sec.UserRoleScope (UserAccountID, OrganizationID, AccessRoleID)
VALUES (@User, @InternalOrg, @Role);
SELECT PublicID FROM core.Organization WHERE OrganizationID = @InternalOrg;
COMMIT TRANSACTION;
"@
        $organization = if ($PSCmdlet.ParameterSetName -eq 'ExistingOrganization') { $OrganizationID } else { [DBNull]::Value }
        $name = if ($NewOrganizationName) { $NewOrganizationName.Trim() } else { [DBNull]::Value }
        [void] $command.Parameters.Add('@OrganizationID', [System.Data.SqlDbType]::UniqueIdentifier)
        $command.Parameters['@OrganizationID'].Value = $organization
        [void] $command.Parameters.AddWithValue('@NewOrganization', $name)
        [void] $command.Parameters.AddWithValue('@Login', $Login.ToLowerInvariant())
        [void] $command.Parameters.AddWithValue('@DisplayName', $DisplayName.Trim())
        [void] $command.Parameters.AddWithValue('@Salt', $salt)
        [void] $command.Parameters.AddWithValue('@Digest', $digest)
        $publicID = $command.ExecuteScalar()
        Write-Output "Created local operator $Login for organization $publicID."
    } finally {
        $command.Dispose()
    }
} finally {
    $connection.Dispose()
    [Array]::Clear($digest, 0, $digest.Length)
    if ($databasePassword) { $databasePassword.Dispose() }
}
