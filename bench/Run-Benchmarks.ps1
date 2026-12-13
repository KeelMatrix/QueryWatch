<#
.SYNOPSIS
  Run the QueryWatch benchmarks and check the exported measurements.
.PARAMETER Filter
  BenchmarkDotNet glob, for example '*RecordThroughputBench.LockList*'.
.PARAMETER Threads
  Run both record-throughput methods for the specified thread counts.
.PARAMETER MaxStdevPct
  Check StdDev/Mean using full JSON statistics before display rounding. Short runs
  must agree with the workload samples and CSV error margins. Zero disables the limit.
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

$methods = @{
    LockList = "'lock[List] + copy-on-complete (production)'"
    ConcurrentQueueSnapshot = "'ConcurrentQueue + snapshot (alternative)'"
}

function Assert-DisplayedDuration([string]$value, [decimal]$nanoseconds, [switch]$Positive) {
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
    $displayed = [decimal]::Parse($Matches[1] + $Matches[2], [cultureinfo]::InvariantCulture)
    # Check that the statistic could have produced this cell at its printed
    # precision. Neither the cell nor its precision enters the limit check.
    $digits = ([string]$Matches[2]).TrimStart('.').Length
    $unit = [decimal]::Parse("1e-$digits", [Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture) * $factor
    if (($Positive -and $displayed -le 0) -or [math]::Abs($displayed * $factor - $nanoseconds) * 2 -gt $unit) {
        throw "Benchmark duration '$value' does not match $nanoseconds ns."
    }
}

function Assert-UniqueProperties($element) {
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($property in $element.EnumerateObject()) {
        if (!$names.Add($property.Name)) { throw "Duplicate benchmark field $($property.Name)." }
    }
}

function ConvertTo-ExportedDecimal([double]$value) {
    # Match the exporter's round-trip JSON numbers. A direct decimal cast
    # would shorten doubles to 15 significant digits.
    $culture = [cultureinfo]::InvariantCulture
    return [decimal]::Parse($value.ToString('R', $culture), [Globalization.NumberStyles]::Float, $culture)
}

function Assert-ShortRunStatistics($item, [decimal[]]$original, $mean, $deviation, $name) {
    # Only the final workload iterations contribute to the exported statistics.
    $iterations = [Collections.Generic.HashSet[int]]::new()
    [double[]]$values = @(foreach ($measurement in $item.GetProperty('Measurements').EnumerateArray()) {
        Assert-UniqueProperties $measurement
        if ($measurement.GetProperty('IterationMode').GetString() -cne 'Workload' -or
            $measurement.GetProperty('IterationStage').GetString() -cne 'Result') { continue }
        $index = $measurement.GetProperty('IterationIndex').GetInt32()
        $operations = $measurement.GetProperty('Operations').GetInt64()
        $time = $measurement.GetProperty('Nanoseconds').GetDouble()
        if ($measurement.GetProperty('LaunchIndex').GetInt32() -ne 1 -or $index -notin 1,2,3 -or
            !$iterations.Add($index) -or $operations -le 0 -or $time -lt 0) {
            throw "Invalid workload iteration for $name."
        }
        $time / $operations
    })
    if ($values.Length -ne $original.Length) { throw "Incomplete workload results for $name." }
    # BenchmarkDotNet computes moments on the sorted per-operation times.
    [array]::Sort($original)
    [array]::Sort($values)
    for ($i = 0; $i -lt $values.Length; $i++) {
        if ($original[$i] -ne (ConvertTo-ExportedDecimal $values[$i])) {
            throw "Workload results disagree with the samples for $name."
        }
    }
    $average = [Linq.Enumerable]::Average($values)
    $sum = 0.0
    foreach ($value in $values) {
        $delta = $value - $average
        $sum += $delta * $delta
    }
    $sd = [math]::Sqrt($sum / ($values.Length - 1))
    if ($mean -ne (ConvertTo-ExportedDecimal $average) -or $deviation -ne (ConvertTo-ExportedDecimal $sd)) {
        throw "Mean or sample deviation disagrees with the measurements for $name."
    }
}

function Read-BenchmarkStatistics($path) {
    # GetDecimal reads the JSON number directly, without a double conversion.
    $document = [Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText($path))
    try {
        Assert-UniqueProperties $document.RootElement
        $results = [hashtable]::new([StringComparer]::Ordinal)
        foreach ($item in $document.RootElement.GetProperty('Benchmarks').EnumerateArray()) {
            Assert-UniqueProperties $item
            $method = $item.GetProperty('Method').GetString()
            $title = $item.GetProperty('MethodTitle').GetString()
            $parameters = $item.GetProperty('Parameters').GetString()
            if ($methods.Keys -cnotcontains $method -or $methods[$method] -cne $title -or
                $item.GetProperty('Namespace').GetString() -cne 'KeelMatrix.QueryWatch.Benchmarks' -or
                $item.GetProperty('Type').GetString() -cne 'RecordThroughputBench' -or
                $parameters -cnotmatch '^Threads=([0-9]+)&EventsPerThread=2000$') {
                throw "Unexpected benchmark identity in $path."
            }
            $n = $Matches[1]
            $name = "KeelMatrix.QueryWatch.Benchmarks.RecordThroughputBench.$method(Threads: $n, EventsPerThread: 2000)"
            $short = "RecordThroughputBench.${title}: ShortRun(IterationCount=3, LaunchCount=1, WarmupCount=3) [Threads=$n, EventsPerThread=2000]"
            if ($item.GetProperty('FullName').GetString() -cne $name -or
                ($Job -eq 'Short' -and $item.GetProperty('DisplayInfo').GetString() -cne $short)) {
                throw "Mismatched benchmark or job for $name."
            }
            $stats = $item.GetProperty('Statistics')
            Assert-UniqueProperties $stats
            $count = $stats.GetProperty('N').GetInt32()
            $samples = $stats.GetProperty('OriginalValues')
            if ($count -lt 1 -or ($Job -eq 'Short' -and $count -ne 3) -or $samples.GetArrayLength() -ne $count) {
                throw "Incomplete measurements for $name."
            }
            [decimal[]]$original = foreach ($sample in $samples.EnumerateArray()) { $sample.GetDecimal() }
            if ($original -lt 0) { throw "Negative measurement for $name." }
            $mean = $stats.GetProperty('Mean').GetDecimal()
            $deviation = $stats.GetProperty('StandardDeviation').GetDecimal()
            if ($mean -le 0 -or $deviation -lt 0) { throw "Invalid statistics for $title in $path." }
            $result = @{ Mean = $mean; StdDev = $deviation }
            if ($Job -eq 'Short') {
                Assert-ShortRunStatistics $item $original $mean $deviation $name
                $interval = $stats.GetProperty('ConfidenceInterval')
                Assert-UniqueProperties $interval
                $result.Margin = $interval.GetProperty('Margin').GetDecimal()
                if ($result.Margin -lt 0 -or ($result.Margin -eq 0) -ne ($deviation -eq 0)) {
                    throw "Invalid confidence margin for $name."
                }
            }
            $results.Add("$title|$parameters", $result)
        }
        return $results
    } finally {
        $document.Dispose()
    }
}

function Read-BenchmarkReport($path) {
    $statistics = Read-BenchmarkStatistics ($path -creplace '\.csv$', '-full-compressed.json')
    $parser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new($path)
    try {
        $parser.SetDelimiters(',')
        $columns = $parser.ReadFields()
        $required = @('Method','Job','Mean','Threads','EventsPerThread')
        if ($Job -eq 'Short') { $required += 'IterationCount','LaunchCount','WarmupCount','Error' }
        # BenchmarkDotNet can hide StdDev for a group of constant samples.
        $hiddenDeviation = $Job -eq 'Short' -and $columns -notcontains 'StdDev' -and
            !($statistics.Values.StdDev -ne 0)
        if (!$hiddenDeviation) { $required += 'StdDev' }
        foreach ($name in $required) {
            if ($columns -cnotcontains $name -or @($columns -eq $name).Count -ne 1) {
                throw "Missing or duplicate $name in $path."
            }
        }
        $count = 0
        while (!$parser.EndOfData) {
            $fields = $parser.ReadFields()
            if ($fields.Length -ne $columns.Length) { throw "Invalid row width in $path." }
            $row = @{}
            foreach ($name in $required) { $row[$name] = $fields[[array]::IndexOf($columns, $name)] }
            if ($hiddenDeviation) { $row.StdDev = '0 ns' }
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
            $key = "$($row.Method)|Threads=$($row.Threads)&EventsPerThread=$($row.EventsPerThread)"
            if (!$statistics.ContainsKey($key)) { throw "Missing JSON statistics for $case." }
            $mean = $statistics[$key].Mean
            $stdDev = $statistics[$key].StdDev
            Assert-DisplayedDuration $row.Mean $mean -Positive
            Assert-DisplayedDuration $row.StdDev $stdDev
            if ($Job -eq 'Short') { Assert-DisplayedDuration $row.Error $statistics[$key].Margin }
            $statistics.Remove($key)
            $exceeded = $MaxStdevPct -gt 0 -and $stdDev * 100 -gt $mean * $MaxStdevPct
            $pct = ($stdDev * 100 / $mean).ToString('0.00####', [cultureinfo]::InvariantCulture)
            [pscustomobject]@{
                Exceeded = $exceeded
                Result = "$case | $($row.Job) | $($row.Mean) | $($row.StdDev) | $pct%"
            }
            $count++
        }
        if (!$count) { throw "No measurements in $path." }
        if ($statistics.Count) { throw "Unmatched JSON statistics for $path." }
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
        foreach ($method in $methods.Values) {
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
    $jsonFiles = @(Get-ChildItem -LiteralPath "$destination/results" -File -Filter '*-report-full-compressed.json')
    if ($jsonFiles.Count -ne $files.Count) { throw "Expected a full JSON report per CSV in $destination." }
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
