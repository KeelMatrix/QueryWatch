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
    Set-Content $notes "## [Unreleased]`n`n$final`n`n### Fixed`n- Fixed report generation.`n`n## [$($version)0] - $date`n"
    & $check -Tag $tag -ChangelogPath $notes -PackageDirectory $PackageDirectory
    $next = [version]$version
    $nextTag = "v$($next.Major).$($next.Minor).$($next.Build + 1)"
    foreach ($wrongTag in "V$version", "$tag-rc.1", "v0$version", "$tag.0", $nextTag) {
        Assert-Rejected 'release tag' { & $check -Tag $wrongTag -ChangelogPath $notes -PackageDirectory $PackageDirectory }
    }
    foreach ($invalid in @(
        '## [Unreleased]'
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
    Write-Host 'Release checks passed.'
}
finally { $temp.Delete($true) }
