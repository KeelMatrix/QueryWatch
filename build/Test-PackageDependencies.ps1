param(
    [string] $PackageDirectory = "$PSScriptRoot/../artifacts/packages",
    [string] $Version = ([xml](Get-Content -Raw "$PSScriptRoot/../Directory.Build.props")).SelectSingleNode('/Project/PropertyGroup/Version').InnerText,
    [switch] $IncludeTool
)
$ErrorActionPreference = 'Stop'
$central = [xml](Get-Content -Raw "$PSScriptRoot/../Directory.Packages.props")

function Get-CentralVersion([string] $Id) {
    $item = $central.SelectSingleNode("/Project/ItemGroup/PackageVersion[@Include='$Id']")
    if (!$item.Version) { throw "Missing central version for $Id." }
    $item.Version
}

function Read-PackageGroups([string] $Id) {
    $path = Join-Path $PackageDirectory "$Id.$Version.nupkg"
    $archive = [IO.Compression.ZipFile]::OpenRead($path)
    try {
        $metadata = & "$PSScriptRoot/Read-PackageManifest.ps1" $archive $Id $Version
        if (@($metadata.dependencies).Count -ne 1 -or $metadata.dependencies.dependency) {
            throw "Expected grouped dependencies for $Id."
        }
        $metadata.dependencies.group
    }
    finally { $archive.Dispose() }
}

function Assert-Dependency($Group, $Id, $Expected) {
    $dependencies = @($Group.dependency | Where-Object id -eq $Id)
    if ($dependencies.Count -ne 1 -or $dependencies[0].version -ne $Expected) {
        throw "Expected $Id $Expected for $($Group.targetFramework), found $($dependencies.version)"
    }
}

$core = @(Read-PackageGroups 'KeelMatrix.QueryWatch')
$standard = @($core | Where-Object targetFramework -eq '.NETStandard2.0')
$net8 = @($core | Where-Object targetFramework -eq 'net8.0')
if ($core.Count -ne 2 -or $standard.Count -ne 1 -or $net8.Count -ne 1) {
    throw 'Expected one core group each for .NET Standard 2.0 and .NET 8.'
}
$json = @($standard[0].dependency | Where-Object id -eq 'System.Text.Json')
if ($json.Count -ne 1 -or $json[0].version -notmatch '^10\.0\.\d+$' -or [version]$json[0].version -lt [version]'10.0.16') {
    throw "Expected a System.Text.Json 10.0.x minimum of at least 10.0.16 for .NET Standard, found $($json.version)"
}
if ($net8[0].dependency.id -contains 'System.Text.Json') {
    throw 'The .NET 8 core must use framework JSON.'
}
foreach ($group in $core) {
    Assert-Dependency $group 'KeelMatrix.Telemetry' '[0.1.1, 0.2.0)'
    Assert-Dependency $group 'KeelMatrix.Redaction' (Get-CentralVersion 'KeelMatrix.Redaction')
}
Assert-Dependency $standard[0] 'System.Text.Json' (Get-CentralVersion 'System.Text.Json')
if ($standard[0].dependency.Count -ne 3 -or $net8[0].dependency.Count -ne 2) {
    throw 'Unexpected core dependency.'
}

$adapter = @(Read-PackageGroups 'KeelMatrix.QueryWatch.EfCore')
if ($adapter.Count -ne 1 -or $adapter[0].targetFramework -ne 'net8.0') {
    throw 'Expected one .NET 8 adapter group.'
}
Assert-Dependency $adapter[0] 'KeelMatrix.QueryWatch' "[$Version]"
foreach ($id in 'Microsoft.EntityFrameworkCore', 'Microsoft.EntityFrameworkCore.Relational', 'Microsoft.Extensions.Caching.Memory') {
    Assert-Dependency $adapter[0] $id (Get-CentralVersion $id)
}
if ($adapter[0].dependency.Count -ne 4) { throw 'Unexpected adapter dependency.' }

if ($IncludeTool) {
    $tool = @(Read-PackageGroups 'qwatch')
    if ($tool.Count -ne 1 -or $tool[0].targetFramework -ne 'net8.0') {
        throw 'Expected only Telemetry in the .NET 8 tool group.'
    }
    Assert-Dependency $tool[0] 'KeelMatrix.Telemetry' '[0.1.1]'
    if (@($tool[0].dependency).Count -ne 1) { throw 'Unexpected tool dependency.' }
}
Write-Host "Verified QueryWatch $Version core and EF Core dependencies."
