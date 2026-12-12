param(
    [Parameter(Mandatory)][string] $Tag,
    [string] $PackageDirectory = "$PSScriptRoot/../artifacts/packages",
    [string] $ChangelogPath = "$PSScriptRoot/../CHANGELOG.md"
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

function Get-ReleaseText([string] $Markdown) {
    $text = [Net.WebUtility]::HtmlDecode($Markdown) -replace '<[^>]*>|[`*_~]', ''
    $text.Trim()
}

function Assert-NoReleaseHold([string] $Text) {
    # A named standard is not a release status. A date alone never exempts a draft.
    $bareHold = $Text -match '(?m)^\W*hold\b'
    $text = $Text -replace '\s+', ' ' -replace '\bJSON Schema Draft (2019-09|2020-12)\b', 'JSON Schema'
    if ($bareHold -or $text -match '\b(planned|draft|unreleased|unpublished|pending|TBD|TODO|TBA|coming soon)\b' -or
        $text -match '\b(do not (release|publish)|on hold|not (yet )?(ready|released|published|available|for (release|publication)))\b' -or
        $text -match '\b(status|release)\W+hold\b|\bhold (the )?(release|publication|publishing)\b|\bhold\W*$') {
        throw 'Expected finalized changelog notes without a release hold.'
    }
}

function Assert-ReleaseNotes([string] $Version) {
    # Use top-level Markdown headings as boundaries. Examples in code blocks
    # and HTML comments must never open or close a release section.
    $notes = Get-Content -Raw -LiteralPath $ChangelogPath
    if (!$notes) { throw 'Empty changelog.' }
    $starts = @(foreach ($block in (ConvertFrom-Markdown -InputObject $notes).Tokens) {
        if ($block.Level -eq 2) { $block.Span.Start }
    })
    $starts += $notes.Length
    $comments = '(?s)<!--.*?(?:-->|\z)'
    Assert-NoReleaseHold (Get-ReleaseText ($notes.Substring(0, $starts[0]) -replace $comments, ''))
    $sections = @(for ($i = 0; $i -lt $starts.Count - 1; $i++) {
        $section = $notes.Substring($starts[$i], $starts[$i + 1] - $starts[$i])
        if ($section -notmatch '^##[ \t]+') { throw 'Expected plain changelog headings.' }
        $section.Substring($Matches[0].Length) -replace $comments, ''
    })
    # Only an empty Unreleased heading may precede the latest release.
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
            $text = Get-ReleaseText $item
            Assert-NoReleaseHold $text
            if ($text -notmatch '\p{L}' -or $text -match '^(none|n/?a|no\s+changes?|placeholder)\W*$') {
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

function Assert-Payload($Archive, $Files, [string] $Name, [string] $Version) {
    $assets = @($Archive.Entries | Where-Object FullName -match '^(lib|tools|ref|runtimes)[/\\]|\.(dll|pdb)$')
    if ($assets.Count -ne $Files.Count -or (Compare-Object @($Files.Keys) $assets.FullName -CaseSensitive)) {
        throw "Unexpected payload for $Name. Expected $($Files.Keys). Found $($assets.FullName)."
    }
    foreach ($entry in $assets) {
        $file = $Files[$entry.FullName]
        $stream = $entry.Open()
        try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
        finally { $stream.Dispose() }
        # Verify the public net8.0 DLL independently of the local restore cache.
        if ($entry.Name -ceq 'KeelMatrix.Telemetry.dll' -and
            $hash -ne '727C5F657148A4CDC2B99776AE600606E56AB9C837BA644B675A6B91C69B3367') {
            throw 'Expected the NuGet.org KeelMatrix.Telemetry 0.1.1 net8.0 payload.'
        }
        if (!$entry.Length -or $hash -ne (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash) {
            throw "Packed payload $($entry.FullName) does not match $file."
        }
        if ($entry.Name -ceq "$Name.dll") {
            $assembly = [Reflection.AssemblyName]::GetAssemblyName($file)
            $fileVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($file).FileVersion
            if ($assembly.Name -cne $Name -or $assembly.Version.ToString() -ne "$Version.0" -or $fileVersion -ne "$Version.0") {
                throw "Unexpected assembly or file version for $($entry.FullName). Got $assembly and file version $fileVersion."
            }
        }
    }
}

$commit = git -C $root rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or !$commit) { throw 'Cannot determine release commit.' }
foreach ($id in $projects.Keys) {
    $name = [IO.Path]::GetFileNameWithoutExtension($projects[$id])
    $projectDir = Split-Path -Parent (Join-Path $root $projects[$id])
    $bin = "$projectDir/bin/Release"
    $primary = @{}
    $symbols = @{}
    if ($id -eq 'qwatch') {
        $folder = 'tools/net8.0/any'
        foreach ($file in "$name.dll", "$name.pdb", "$name.runtimeconfig.json", 'KeelMatrix.Telemetry.dll') {
            $primary["$folder/$file"] = "$bin/net8.0/$file"
        }
        # Tool packing generates a publish-specific dependency file.
        $primary["$folder/$name.deps.json"] = "$bin/net8.0/publish/$name.deps.json"
        $primary["$folder/DotnetToolSettings.xml"] = "$projectDir/obj/DotnetToolSettings.xml"
        $symbols["$folder/$name.pdb"] = "$bin/net8.0/$name.pdb"
    }
    else {
        $targets = @('net8.0')
        if ($id -eq 'KeelMatrix.QueryWatch') { $targets += 'netstandard2.0' }
        foreach ($target in $targets) {
            $primary["lib/$target/$name.dll"] = "$bin/$target/$name.dll"
            $primary["lib/$target/$name.xml"] = "$bin/$target/$name.xml"
            $symbols["lib/$target/$name.pdb"] = "$bin/$target/$name.pdb"
        }
    }
    foreach ($extension in 'nupkg', 'snupkg') {
        $path = Join-Path $PackageDirectory "$id.$version.$extension"
        $archive = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            $metadata = & "$PSScriptRoot/Read-PackageManifest.ps1" $archive $id $version
            if ($metadata.repository.commit -ne $commit) {
                throw "Expected $id $version at $commit in $path."
            }
            $files = if ($extension -eq 'nupkg') { $primary } else { $symbols }
            Assert-Payload $archive $files $name $version
        }
        finally { $archive.Dispose() }
    }
}
Write-Host "Verified $Tag and all release packages at $commit."
