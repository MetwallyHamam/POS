[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('\AAEye-[A-Za-z0-9-]{1,40}\z')]
    [string] $SiteName,

    [Parameter(Mandatory)]
    [ValidateRange(1024, 65535)]
    [int] $Port
)

$ErrorActionPreference = 'Stop'
$appcmd = Join-Path $env:windir 'System32/inetsrv/appcmd.exe'
$frontend = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'Release/FrontEnd')).Path
$backend = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'Release/BackEnd')).Path

function Invoke-AppCmd {
    & $appcmd @args
    if ($LASTEXITCODE -ne 0) {
        throw "IIS configuration command failed (exit $LASTEXITCODE)."
    }
}

$modules = @(Invoke-AppCmd list modules /text:name)
if ($modules -notcontains 'httpPlatformHandler') {
    throw 'IIS HTTP Platform Handler is required.'
}

$siteNames = @(Invoke-AppCmd list site /text:name)
$poolNames = @(Invoke-AppCmd list apppool /text:name)
if ($siteNames -contains $SiteName -or $poolNames -contains $SiteName) {
    throw "A site or application pool named $SiteName already exists."
}
if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) {
    throw "Port $Port is already in use."
}

$poolCreated = $false
$siteCreated = $false
try {
    Invoke-AppCmd add apppool "/name:$SiteName" '/managedRuntimeVersion:' '/processModel.identityType:ApplicationPoolIdentity'
    $poolCreated = $true
    Invoke-AppCmd add site "/name:$SiteName" "/bindings:http/127.0.0.1:${Port}:" "/physicalPath:$frontend"
    $siteCreated = $true
    Invoke-AppCmd set app "$SiteName/" "/applicationPool:$SiteName"
    Invoke-AppCmd add app "/site.name:$SiteName" '/path:/api' "/physicalPath:$backend" "/applicationPool:$SiteName"
    Invoke-AppCmd list site $SiteName
} catch {
    if ($siteCreated) { & $appcmd delete site $SiteName }
    if ($poolCreated) { & $appcmd delete apppool $SiteName }
    throw
}
