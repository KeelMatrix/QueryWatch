# A clean NuGet v1 vulnerability report contains only the path for each project.
# Findings (direct or transitive) add framework details. Reject diagnostics and
# unknown shapes as well, even when dotnet returns success.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Push-Location "$PSScriptRoot/.."
try {
    $solution = 'KeelMatrix.QueryWatch.sln'
    $output = dotnet list $solution package --vulnerable --include-transitive --format json --output-version 1 2>&1
    $status = $LASTEXITCODE
    $report = $output -join [Environment]::NewLine
    Write-Host $report
    if ($env:GITHUB_STEP_SUMMARY) {
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value @('### Dependency audit', '~~~json', $report, '~~~')
    }
    if ($status -ne 0) { exit $status }

    $expected = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($line in Get-Content $solution) {
        if ($line -match '^Project\(.*?\) = "[^"]+", "([^"]+\.csproj)"') {
            $path = [IO.Path]::GetFullPath((Join-Path $PWD $Matches[1])).Replace('\', '/')
            if (!$expected.Add($path)) { throw "Duplicate solution project $path" }
        }
    }
    $count = $expected.Count
    if (!$count) { throw 'No solution projects found.' }

    $document = [System.Text.Json.JsonDocument]::Parse($report)
    try {
        $root = $document.RootElement
        $fields = $root.EnumerateObject().Name | Sort-Object
        if (($fields -join ',') -cne 'parameters,projects,sources,version' -or
            $root.GetProperty('version').GetInt32() -ne 1 -or
            $root.GetProperty('parameters').GetString() -cne '--vulnerable --include-transitive' -or
            $root.GetProperty('sources').GetArrayLength() -ne 1 -or
            $root.GetProperty('sources')[0].GetString() -cne 'https://api.nuget.org/v3/index.json') {
            throw 'Unexpected vulnerability report, diagnostics or audit source.'
        }
        foreach ($project in $root.GetProperty('projects').EnumerateArray()) {
            if (($project.EnumerateObject().Name -join ',') -cne 'path') {
                throw 'Vulnerable packages or unexpected project details in audit report.'
            }
            $path = $project.GetProperty('path').GetString().Replace('\', '/')
            if (!$expected.Remove($path)) { throw "Unexpected or duplicate audit project $path" }
        }
        if ($expected.Count) { throw "Missing audit projects: $($expected -join ', ')" }
        Write-Host "No direct or transitive advisories across $count solution projects."
    } finally {
        $document.Dispose()
    }
} finally {
    Pop-Location
}
