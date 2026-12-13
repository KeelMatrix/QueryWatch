<#
.SYNOPSIS
  Run the QueryWatch benchmarks and check the exported measurements.
.PARAMETER Filter
  BenchmarkDotNet glob, for example '*RecordThroughputBench.LockList*'.
.PARAMETER Threads
  Run both record-throughput methods for the specified thread counts.
.PARAMETER MaxStdevPct
  Fail when any StdDev/Mean exceeds this percentage. Zero disables the limit.
.PARAMETER ArtifactsRoot
  Destination relative to the repository root, or an absolute path.
.PARAMETER Ci
  Write a Markdown summary and skip the local cooldown.
#>
[CmdletBinding(DefaultParameterSetName='Filter')]
param(
    [Parameter(ParameterSetName='Filter')][string]$Filter = '*',
    [Parameter(Mandatory, ParameterSetName='Threads')][int[]]$Threads,
    [ValidateSet('Default','Short','Medium','Long')][string]$Job = 'Default',
    [string]$Framework = 'net8.0',
    [string]$ArtifactsRoot = 'artifacts/benchmarks',
    [ValidateRange('NonNegative')][decimal]$MaxStdevPct = 0,
    [switch]$Ci,
    [int]$CoolDownSec = 480,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function ConvertTo-Nanoseconds([string]$value) {
    # BenchmarkDotNet's invariant CSV quotes values with thousands separators.
    if ($value -cnotmatch '^([0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(\.[0-9]+)?\s*(ns|us|μs|µs|ms|s)$') {
        throw "Invalid benchmark duration '$value'."
    }
    $factor = switch -CaseSensitive ($Matches[3]) {
        'ns' { 1 }
        'ms' { 1000000 }
        's'  { 1000000000 }
        default { 1000 }
    }
    return [decimal]::Parse($Matches[1] + $Matches[2], [cultureinfo]::InvariantCulture) * $factor
}

function Read-BenchmarkReport($path) {
    $parser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new($path)
    try {
        $parser.SetDelimiters(',')
        $columns = $parser.ReadFields()
        $required = @('Method','Job','Mean','StdDev')
        if ($Job -eq 'Short') { $required += 'IterationCount','LaunchCount','WarmupCount' }
        if ($Threads) { $required += 'Threads','EventsPerThread' }
        foreach ($name in $required) {
            if (@($columns -ceq $name).Count -ne 1) { throw "Missing or duplicate $name in $path." }
        }
        $count = 0
        while (!$parser.EndOfData) {
            $fields = $parser.ReadFields()
            if ($fields.Length -ne $columns.Length) { throw "Invalid row width in $path." }
            $row = @{}
            foreach ($name in $required) { $row[$name] = $fields[[array]::IndexOf($columns, $name)] }
            if ([string]::IsNullOrWhiteSpace($row.Method) -or [string]::IsNullOrWhiteSpace($row.Job)) {
                throw "Missing method or job in $path."
            }
            if ($Job -eq 'Short' -and ($row.Job -cne 'ShortRun' -or $row.IterationCount -ne '3' -or
                $row.LaunchCount -ne '1' -or $row.WarmupCount -ne '3')) {
                throw "Expected a ShortRun measurement in $path."
            }
            $case = $row.Method
            if ($Threads) {
                $case += " (Threads=$($row.Threads), EventsPerThread=$($row.EventsPerThread))"
                if (!$expected.Remove($case)) { throw "Unexpected or duplicate benchmark $case." }
            }
            $mean = ConvertTo-Nanoseconds $row.Mean
            $stdDev = ConvertTo-Nanoseconds $row.StdDev
            if ($mean -le 0) { throw "Expected a positive mean for $case." }
            $exceeded = $MaxStdevPct -gt 0 -and $stdDev * 100 -gt $mean * $MaxStdevPct
            $pct = ($stdDev * 100 / $mean).ToString('0.00####', [cultureinfo]::InvariantCulture)
            [pscustomobject]@{
                Exceeded = $exceeded
                Result = "$case | $($row.Job) | $($row.Mean) | $($row.StdDev) | $pct%"
            }
            $count++
        }
        if (!$count) { throw "No measurements in $path." }
    } finally {
        $parser.Dispose()
    }
}

$projects = @(Get-ChildItem -Path $PSScriptRoot -Recurse -Filter *.Benchmarks.csproj)
if (!$projects.Count) { throw "No benchmark projects under $PSScriptRoot." }
if ($DryRun) { $projects.FullName; exit 0 }

$filters = @($Filter)
$expected = [Collections.Generic.HashSet[string]]::new()
if ($Threads) {
    $filters = foreach ($n in $Threads) {
        foreach ($method in "'lock[List] + copy-on-complete (production)'", "'ConcurrentQueue + snapshot (alternative)'") {
            [void]$expected.Add("$method (Threads=$n, EventsPerThread=2000)")
        }
        "*RecordThroughputBench.*(Threads: $n, EventsPerThread: 2000)"
    }
}

$root = [IO.Path]::GetFullPath($ArtifactsRoot, (Split-Path $PSScriptRoot))
$run = New-Item -ItemType Directory -Path (Join-Path $root (Get-Date -Format 'yyyyMMdd-HHmmss-fffffff'))
$rows = foreach ($project in $projects) {
    $destination = Join-Path $run.FullName $project.BaseName
    # CSV, GitHub Markdown and HTML are default exporters. Add full JSON.
    $options = @('--filter') + $filters + @('--artifacts', $destination, '--exporters', 'json')
    if ($Job -ne 'Default') { $options += '--job', $Job }
    Write-Host "Running $($project.Name) $options"
    Push-Location $project.DirectoryName
    try {
        & dotnet run --project $project.FullName -c Release -f $Framework -- @options | Out-Host
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    } finally {
        Pop-Location
    }
    $files = @(Get-ChildItem -LiteralPath "$destination/results" -File -Filter '*-report.csv')
    if (!$files.Count) { throw "No benchmark CSV reports in $destination." }
    foreach ($file in $files) {
        Write-Host "Checking $($file.FullName)"
        Read-BenchmarkReport $file.FullName
    }
}
if ($expected.Count) { throw "Missing benchmarks: $($expected -join ', ')" }

$summary = @(
    '# Benchmark results'
    'Method | Job | Mean | StdDev | StdDev / Mean'
    '--- | --- | --- | --- | ---'
    $rows.Result
)
$summary | ForEach-Object { Write-Host $_ }
if ($Ci) {
    Set-Content -LiteralPath "$run/SUMMARY.md" -Value $summary
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $summary }
}
if ($rows.Exceeded -contains $true) {
    Write-Host "Benchmark variability exceeded $MaxStdevPct%."
    exit 4
}
if ($CoolDownSec -gt 0 -and !$Ci) { Start-Sleep -Seconds $CoolDownSec }
exit 0
