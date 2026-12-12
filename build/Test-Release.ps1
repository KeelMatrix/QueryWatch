param(
    [Parameter(Mandatory)][string] $Tag,
    [string] $PackageDirectory = "$PSScriptRoot/../artifacts/packages",
    [string] $ChangelogPath = "$PSScriptRoot/../CHANGELOG.md"
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

function Assert-ReleaseNotes([string] $Version) {
    # Only an empty Unreleased heading may precede the latest release.
    $sections = @((Get-Content -Raw -LiteralPath $ChangelogPath) -split '(?m)^ {0,3}##[ \t]+' | Select-Object -Skip 1)
    if ($sections.Count -and $sections[0].Trim() -eq '[Unreleased]') {
        $sections = @($sections | Select-Object -Skip 1)
    }
    # Accept only the repository's plain release headings. A decorated second
    # heading must not hide a duplicate or move draft text outside the check.
    $heading = '^\[([0-9]+\.[0-9]+\.[0-9]+)\][ \t]+-[ \t]+([0-9]{4}-[0-9]{2}-[0-9]{2})[ \t]*\r?(?:\n|$)'
    $versions = @(foreach ($section in $sections) {
        if ($section -notmatch $heading) { throw 'Expected plain dated changelog headings.' }
        $Matches[1]
    })
    if (@($versions -eq $Version).Count -ne 1 -or $versions[0] -ne $Version) {
        throw "Expected one dated changelog entry for $Version as the latest release."
    }
    $release = [regex]::Match($sections[0], $heading)
    $date = [datetime]::MinValue
    if (![datetime]::TryParseExact($release.Groups[2].Value, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture, 'None', [ref]$date) -or
        $date -gt [datetime]::UtcNow.Date) {
        throw "Invalid changelog date for $Version."
    }
    $categories = $sections[0].Substring($release.Length) -split '(?m)^ {0,3}###[ \t]+'
    if ($categories.Count -lt 2 -or $categories[0].Trim()) { throw 'Expected changelog categories.' }
    foreach ($category in $categories | Select-Object -Skip 1) {
        $parts = $category.Trim() -split '(?m)^ {0,3}[-*][ \t]+'
        if ($parts.Count -lt 2 -or $parts[0].Trim() -notin 'Added','Changed','Deprecated','Removed','Fixed','Security') {
            throw 'Expected a list of changes in each changelog category.'
        }
        foreach ($item in $parts | Select-Object -Skip 1) {
            $text = [Net.WebUtility]::HtmlDecode($item) -replace '(?s)<!--.*?-->|<[^>]*>|[`*_~]', ''
            $text = ($text -replace '\s+', ' ').Trim()
            if ($text -notmatch '\p{L}' -or $text -match '^(none|n/?a|no changes?|placeholder)\W*$' -or
                $text -match '\b(planned|draft(?! [0-9]{4}-[0-9]{2}\b)|unreleased|unpublished|pending|TBD|TODO|TBA|coming soon)\b' -or
                $text -match '\b(do not (release|publish)|on hold|not (yet )?(ready|released|published|available|for (release|publication)))\b') {
                throw "Expected finalized changelog notes for $Version."
            }
        }
    }
}

$version = ([xml](Get-Content -Raw "$root/Directory.Build.props")).SelectSingleNode('/Project/PropertyGroup/Version').InnerText
if ($Tag -cnotmatch '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z' -or $Tag -cne "v$version") {
    throw "Expected release tag v$version from Directory.Build.props, got '$Tag'."
}
Assert-ReleaseNotes $version

$projects = [ordered]@{
    'KeelMatrix.QueryWatch' = 'src/KeelMatrix.QueryWatch/KeelMatrix.QueryWatch.csproj'
    'KeelMatrix.QueryWatch.EfCore' = 'src/KeelMatrix.QueryWatch.EfCore/KeelMatrix.QueryWatch.EfCore.csproj'
    'qwatch' = 'tools/KeelMatrix.QueryWatch.Cli/KeelMatrix.QueryWatch.Cli.csproj'
}

foreach ($id in $projects.Keys) {
    $project = Join-Path $root $projects[$id]
    $properties = dotnet msbuild $project -p:Configuration=Release -getProperty:Version,PackageVersion,AssemblyVersion,FileVersion,PackageId
    if ($LASTEXITCODE -ne 0) { throw "Could not evaluate $project." }
    $values = ($properties | ConvertFrom-Json).Properties
    if ($values.PackageId -cne $id -or $values.Version -ne $version -or $values.PackageVersion -ne $version -or
        $values.AssemblyVersion -ne "$version.0" -or $values.FileVersion -ne "$version.0") {
        throw "Expected $id version $version and assembly/file version $version.0 in $project. Got $properties"
    }
}

$expected = foreach ($id in $projects.Keys) { "$id.$version.nupkg"; "$id.$version.snupkg" }
$actual = @(Get-ChildItem -LiteralPath $PackageDirectory -File -Force | ForEach-Object Name)
if (Compare-Object $expected $actual -CaseSensitive) {
    throw "Unexpected release package set. Expected $expected. Found $actual."
}

& "$PSScriptRoot/Test-PackageDependencies.ps1" -PackageDirectory $PackageDirectory -Version $version -IncludeTool

function Assert-Assembly($Entry, [string] $Name, [string] $Version) {
    # Read PE metadata without loading package code into the validator process.
    $file = [IO.Path]::GetTempFileName()
    try {
        [IO.Compression.ZipFileExtensions]::ExtractToFile($Entry, $file, $true)
        $assembly = [Reflection.AssemblyName]::GetAssemblyName($file)
        $fileVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($file).FileVersion
        if ($assembly.Name -cne $Name -or $assembly.Version.ToString() -ne "$version.0" -or $fileVersion -ne "$version.0") {
            throw "Unexpected assembly or file version for $($Entry.FullName). Got $assembly and file version $fileVersion."
        }
    }
    finally { Remove-Item -LiteralPath $file }
}

$commit = git -C $root rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or !$commit) { throw 'Cannot determine release commit.' }
foreach ($id in $projects.Keys) {
    $name = [IO.Path]::GetFileNameWithoutExtension($projects[$id])
    $folders = switch ($id) {
        'KeelMatrix.QueryWatch' { 'lib/net8.0'; 'lib/netstandard2.0' }
        'KeelMatrix.QueryWatch.EfCore' { 'lib/net8.0' }
        'qwatch' { 'tools/net8.0/any' }
    }
    foreach ($extension in 'nupkg', 'snupkg') {
        $path = Join-Path $PackageDirectory "$id.$version.$extension"
        $archive = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            $metadata = & "$PSScriptRoot/Read-PackageManifest.ps1" $archive $id $version
            if ($metadata.repository.commit -ne $commit) {
                throw "Expected $id $version at $commit in $path."
            }
            $asset = if ($extension -eq 'nupkg') { 'dll' } else { 'pdb' }
            foreach ($folder in $folders) {
                $entries = @($archive.Entries | Where-Object FullName -eq "$folder/$name.$asset")
                if ($entries.Count -ne 1 -or !$entries[0].Length) { throw "Expected one $folder/$name.$asset in $path." }
                if ($asset -eq 'dll') { Assert-Assembly $entries[0] $name $version }
            }
        }
        finally { $archive.Dispose() }
    }
}
Write-Host "Verified $Tag and all release packages at $commit."
