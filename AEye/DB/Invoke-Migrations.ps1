[CmdletBinding()]
param(
    [string] $Server = 'localhost',
    [ValidatePattern('\AAEye_InstallProbe_[a-f0-9]{10}\z')]
    [string] $InstallProbeDatabase,
    [string] $ServerTimeZone,
    [PSCredential] $SqlCredential,
    [switch] $TrustServerCertificate
)

$ErrorActionPreference = 'Stop'
if (-not $ServerTimeZone) {
    if ($Server -ne 'localhost') {
        throw 'Specify the Windows time zone of the SQL Server host with -ServerTimeZone.'
    }
    $ServerTimeZone = (Get-TimeZone).Id
}

$options = [System.Data.SqlClient.SqlConnectionStringBuilder]::new()
$options['Data Source'] = $Server
$options['Initial Catalog'] = if ($InstallProbeDatabase) { $InstallProbeDatabase } else { 'AEye' }
$options['Integrated Security'] = -not $SqlCredential
$options['Encrypt'] = $true
$options['TrustServerCertificate'] = [bool] $TrustServerCertificate
$options['Connect Timeout'] = 5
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
        $command.CommandText = "EXEC sys.sp_set_session_context @key=N'AEye.ServerTimeZone', @value=@TimeZone;"
        $parameter = $command.Parameters.Add('@TimeZone', [System.Data.SqlDbType]::NVarChar, 128)
        $parameter.Value = $ServerTimeZone
        [void] $command.ExecuteNonQuery()
        $command.Parameters.Clear()

        if ($InstallProbeDatabase) {
            $command.CommandText = "EXEC sys.sp_set_session_context @key=N'AEye.InstallProbe', @value=@Database;"
            $parameter = $command.Parameters.Add('@Database', [System.Data.SqlDbType]::NVarChar, 128)
            $parameter.Value = $InstallProbeDatabase
            [void] $command.ExecuteNonQuery()
            $command.Parameters.Clear()
        }

        $directory = Join-Path $PSScriptRoot 'Migrations'
        $migrations = Get-ChildItem -LiteralPath $directory -Filter '*.sql' -File | Sort-Object Name
        foreach ($migration in $migrations) {
            $command.CommandText = Get-Content -LiteralPath $migration.FullName -Raw -Encoding utf8
            try {
                [void] $command.ExecuteNonQuery()
            } catch {
                throw "Migration $($migration.Name) failed: $($_.Exception.GetBaseException().Message)"
            }
            Write-Output "Verified $($migration.Name)"
        }
    } finally {
        $command.Dispose()
    }
} finally {
    $connection.Dispose()
    if ($password) { $password.Dispose() }
}
