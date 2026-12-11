[CmdletBinding()]
param(
    [PSCredential] $SqlCredential,
    [switch] $TrustServerCertificate
)

$ErrorActionPreference = 'Stop'
$directory = Join-Path $PSScriptRoot 'Backups'
[void] (New-Item -ItemType Directory -Path $directory -Force)
$file = Join-Path $directory ('AEye_' + [guid]::NewGuid().ToString('N') + '.bak')

$options = [System.Data.SqlClient.SqlConnectionStringBuilder]::new()
$options['Data Source'] = 'localhost'
$options['Initial Catalog'] = 'master'
$options['Integrated Security'] = -not $SqlCredential
$options['Encrypt'] = $true
$options['TrustServerCertificate'] = [bool] $TrustServerCertificate
$connection = [System.Data.SqlClient.SqlConnection]::new($options.ConnectionString)
if ($SqlCredential) {
    $password = $SqlCredential.Password.Copy()
    $password.MakeReadOnly()
    $connection.Credential = [System.Data.SqlClient.SqlCredential]::new($SqlCredential.UserName, $password)
}

try {
    $connection.Open()
    $command = $connection.CreateCommand()
    try {
        $command.CommandTimeout = 600
        $command.CommandText = 'BACKUP DATABASE [AEye] TO DISK = @Path WITH COPY_ONLY, CHECKSUM; RESTORE VERIFYONLY FROM DISK = @Path WITH CHECKSUM;'
        $parameter = $command.Parameters.Add('@Path', [System.Data.SqlDbType]::NVarChar, 4000)
        $parameter.Value = $file
        [void] $command.ExecuteNonQuery()
        Get-Item -LiteralPath $file
    } finally {
        $command.Dispose()
    }
} finally {
    $connection.Dispose()
    if ($password) { $password.Dispose() }
}
