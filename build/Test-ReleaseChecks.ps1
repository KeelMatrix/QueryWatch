param([string] $PackageDirectory = "$PSScriptRoot/../artifacts/packages")
$ErrorActionPreference = 'Stop'

function Assert-Rejected([string] $Reason, [scriptblock] $Action) {
    try { & $Action }
    catch {
        if (!$_.Exception.Message.Contains($Reason)) { throw }
        return
    }
    throw "Expected rejection for $Reason."
}

$version = ([xml](Get-Content -Raw "$PSScriptRoot/../Directory.Build.props")).SelectSingleNode('/Project/PropertyGroup/Version').InnerText
$tag = "v$version"
$check = "$PSScriptRoot/Test-Release.ps1"
$temp = [IO.Directory]::CreateTempSubdirectory('qwatch-release-')
$notes = Join-Path $temp.FullName 'CHANGELOG.md'
try {
    $date = [datetime]::UtcNow.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $final = "## [$version] - $date`n`n### Changed`n`n- Updated dependencies."
    Set-Content $notes "# Changelog`n<!-- maintenance notes -->`n## [Unreleased]`n`n$final`n- Supports JSON Schema Draft 2020-12.`n`n### Fixed`n- Fixed report generation.`n`n## [$($version)0] - $date`n"
    & $check -Tag $tag -ChangelogPath $notes -PackageDirectory $PackageDirectory
    $next = [version]$version
    $nextTag = "v$($next.Major).$($next.Minor).$($next.Build + 1)"
    foreach ($wrongTag in "V$version", "$tag-rc.1", "v0$version", "$tag.0", $nextTag) {
        Assert-Rejected 'release tag' { & $check -Tag $wrongTag -ChangelogPath $notes -PackageDirectory $PackageDirectory }
    }
    foreach ($invalid in @(
        '## [Unreleased]'
        "<!--`n$final`n-->`n`n## [0.0.1] - $date"
        "~~~markdown`n$final`n~~~"
        "## [$version] - $date`n`n~~~`n### Changed`n- Updated dependencies.`n~~~"
        "$final`n- Status: HOLD"
        "$final`n- Status: Draft 2026-12-12"
        "$final`n- **Status:**`n  _HOLD_"
        "$final`n- Status:`n  **Draft 2020-12**"
        "$final`n- HOLD RELEASE"
        "$final **HOLD**"
        "$final`n- Draft $date"
        "**DO NOT**`nRELEASE $version`n`n$final"
        "Status: _HOLD_`n`n$final"
        "# Changelog`n`n**HOLD**`n`n$final"
        "$final`n`n### Fixed`n- Fixed exports.`n  Release status: **HOLD**"
        $final.Replace('Updated dependencies.', "<!--`n- Valid text.`n-->")
        $final.Replace('### Changed', "<!--`n### Changed`n-->")
        "## [Unreleased]`n`n- Planned changes.`n`n$final"
        "## [$version] - $date"
        "$final`n`n$final"
        $final.Replace($version, '99.99.99')
        $final.Replace($date, '2026-02-29')
        $final.Replace($date, '9999-12-31')
        $final.Replace($date, 'TBD')
        "$final`n- Planned"
        "$final`n- Draft"
        "$final`n- Not yet published"
        "$final`n- DO NOT`n  RELEASE."
        "$final`n- **Status**: Not ready for release."
        "$final`n- Status: Not for publication."
        "$final`n### Fixed"
        "## [$version] - $date`n### Added`n### Fixed`n- Fixed report generation."
        "## **[$version]** - Draft`n$final"
        "$final`n## **[$version]** - Draft"
        "$final`n## [`_$version`_] - Planned"
        foreach ($empty in '_No changes._', '_None._', '_N/A_', '&nbsp;', '<br>', '<!-- details -->', '...') {
            $final.Replace('Updated dependencies.', $empty)
            "$final`n### Added`n- $empty"
        }
    )) {
        Set-Content $notes $invalid
        Assert-Rejected 'changelog' { & $check -Tag $tag -ChangelogPath $notes -PackageDirectory $PackageDirectory }
    }

    # Use manifest-only archives for invalid graphs. Leave the pack outputs intact.
    $dependencies = "$PSScriptRoot/Test-PackageDependencies.ps1"
    $core = 'KeelMatrix.QueryWatch'
    $adapter = "$core.EfCore"
    $manifests = @{}
    foreach ($id in $core, $adapter, 'qwatch') {
        $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $PackageDirectory "$id.$version.nupkg"))
        try {
            $reader = [IO.StreamReader]::new($archive.GetEntry("$id.nuspec").Open())
            try { $manifests[$id] = $reader.ReadToEnd() }
            finally { $reader.Dispose() }
        }
        finally { $archive.Dispose() }
    }
    function Write-Manifest([string] $Id, [xml] $Xml) {
        $path = Join-Path $temp.FullName "$Id.$version.nupkg"
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
        $zip = [IO.Compression.ZipFile]::Open($path, 'Create')
        try {
            $entry = $zip.CreateEntry("$Id.nuspec").Open()
            try { $Xml.Save($entry) }
            finally { $entry.Dispose() }
        }
        finally { $zip.Dispose() }
    }
    foreach ($id in $manifests.Keys) { Write-Manifest $id $manifests[$id] }
    & $dependencies -PackageDirectory $temp.FullName -IncludeTool
    foreach ($id in $manifests.Keys) {
        $xml = [xml]$manifests[$id]
        $xml.package.metadata.version = '0.0.0'
        Write-Manifest $id $xml
        Assert-Rejected 'identity' { & $dependencies -PackageDirectory $temp.FullName -IncludeTool }
        $xml.package.metadata.version = $version
        foreach ($group in $xml.package.metadata.dependencies.group) {
            foreach ($dep in @($group.dependency)) {
                $original = $dep.version
                $dep.version = '0.0.0'
                Write-Manifest $id $xml
                Assert-Rejected $dep.id { & $dependencies -PackageDirectory $temp.FullName -IncludeTool }
                $dep.version = $original
                [void]$group.RemoveChild($dep)
                Write-Manifest $id $xml
                Assert-Rejected $dep.id { & $dependencies -PackageDirectory $temp.FullName -IncludeTool }
                [void]$group.AppendChild($dep)
            }
        }
        $xml.package.metadata.dependencies.RemoveAll()
        Write-Manifest $id $xml
        Assert-Rejected 'group' { & $dependencies -PackageDirectory $temp.FullName -IncludeTool }
        Write-Manifest $id $manifests[$id]
    }
    # Exercise the real validation entry point with a single changed asset.
    # Build disposable archives from just the manifests and runtime/symbol files.
    $fixtures = $temp.CreateSubdirectory('payload').FullName
    Set-Content $notes $final
    function Write-Fixture([string] $Package, [string] $Asset, [string] $Replacement) {
        $source = [IO.Compression.ZipFile]::OpenRead((Join-Path $PackageDirectory $Package))
        $path = Join-Path $fixtures $Package
        try {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
            $zip = [IO.Compression.ZipFile]::Open($path, 'Create')
            try {
                foreach ($entry in $source.Entries) {
                    if ($entry.FullName -notmatch '^lib/|^tools/|\.nuspec$') { continue }
                    if ($entry.FullName -eq $Asset) {
                        if ($Replacement) {
                            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $Replacement, $Asset)
                        }
                        continue
                    }
                    $inputStream = $entry.Open()
                    $outputStream = $zip.CreateEntry($entry.FullName).Open()
                    try { $inputStream.CopyTo($outputStream) }
                    finally { $inputStream.Dispose(); $outputStream.Dispose() }
                }
            }
            finally { $zip.Dispose() }
        }
        finally { $source.Dispose() }
    }
    foreach ($package in Get-ChildItem -LiteralPath $PackageDirectory -File) { Write-Fixture $package.Name }
    $validate = { & $check -Tag $tag -ChangelogPath $notes -PackageDirectory $fixtures }
    & $validate
    function Assert-BadAsset([string] $Package, [string] $Asset, [string] $Replacement) {
        Write-Fixture $Package $Asset $Replacement
        Assert-Rejected 'payload' $validate
        Write-Fixture $Package
    }
    $standard = "$PSScriptRoot/../src/$core/bin/Release/netstandard2.0"
    $adapterBin = "$PSScriptRoot/../src/$adapter/bin/Release/net8.0"
    $telemetry = 'tools/net8.0/any/KeelMatrix.Telemetry.dll'
    Assert-BadAsset "qwatch.$version.nupkg" $telemetry
    Assert-BadAsset "qwatch.$version.nupkg" $telemetry "$adapterBin/$adapter.dll"
    Assert-BadAsset "$core.$version.nupkg" "lib/net8.0/$core.dll" "$standard/$core.dll"
    Assert-BadAsset "$core.$version.snupkg" "lib/net8.0/$core.pdb" "$adapterBin/$adapter.pdb"
    Assert-BadAsset "qwatch.$version.snupkg" "tools/net8.0/any/$core.Cli.pdb" "$standard/$core.pdb"
    Write-Host 'Release checks passed.'
}
finally { $temp.Delete($true) }
