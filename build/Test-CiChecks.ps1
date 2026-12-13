# Exercise the CI scripts with controlled dotnet results, without scanning a
# live feed or starting a benchmark for each failure case.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-Status($case, $expectedStatus, [scriptblock]$action) {
    $global:LASTEXITCODE = 0
    try {
        & $action 6>$null
        $actual = $LASTEXITCODE
    } catch {
        if ($expectedStatus -ne 1) { throw }
        $actual = 1
    }
    if ($actual -ne $expectedStatus) { throw "$case expected $expectedStatus, got $actual" }
    Write-Host "$case -> $actual"
}

function Test-Audit {
    $root = (Resolve-Path "$PSScriptRoot/..").Path
    $projects = @(Get-ChildItem "$root/src/*/*.csproj", "$root/tests/*/*.csproj", "$root/bench/*/*.csproj", "$root/tools/*/*.csproj" |
        ForEach-Object { @{ path = $_.FullName.Replace('\', '/') } })
    if ($projects.Count -ne 10) { throw 'Expected ten QueryWatch projects.' }
    $clean = @{
        version = 1
        parameters = '--vulnerable --include-transitive'
        sources = @('https://api.nuget.org/v3/index.json')
        projects = $projects
    }
    function dotnet {
        if (($args -join ' ') -cne 'list KeelMatrix.QueryWatch.sln package --vulnerable --include-transitive --format json --output-version 1') {
            throw "Unexpected scan: $args"
        }
        $global:LASTEXITCODE = $scannerStatus
        $fixture
    }
    $scannerStatus = 0
    $scan = { & "$PSScriptRoot/Test-DependencyAudit.ps1" }
    $fixture = $clean | ConvertTo-Json -Depth 10
    Assert-Status 'Clean solution' 0 $scan
    foreach ($field in 'topLevelPackages', 'transitivePackages') {
        $package = @{ id = 'Sample'; resolvedVersion = '1.0.0'; vulnerabilities = @(@{ severity = 'High' }) }
        $projects[-1].frameworks = @(@{ framework = 'net8.0'; $field = @($package) })
        $fixture = $clean | ConvertTo-Json -Depth 10
        Assert-Status "Advisory in $field" 1 $scan
        $projects[-1].Remove('frameworks')
    }
    foreach ($fixture in '', '{', '{}', '[]') {
        Assert-Status "Unusable scan '$fixture'" 1 $scan
    }
    foreach ($change in @(
        @{ projects = @() }
        @{ projects = $projects[0..8] }
        @{ projects = $projects[0..8] + $projects[0] }
        @{ projects = $projects[0..8] + @{ path = 'other.csproj' } }
        @{ parameters = '--vulnerable' }
        @{ sources = @() }
        @{ output = 'warning' }
    )) {
        $copy = $clean.Clone()
        foreach ($key in $change.Keys) { $copy[$key] = $change[$key] }
        $fixture = $copy | ConvertTo-Json -Depth 10
        Assert-Status "Incomplete scan ($key)" 1 $scan
    }
    $scannerStatus = 37
    $fixture = $clean | ConvertTo-Json -Depth 10
    Assert-Status 'Scanner failure' 37 $scan
}

function Test-Benchmarks($directory) {
    function New-Measurement($method, $title, $mean, $deviation, $margin, $samples) {
        if (!$samples) { $samples = @(($mean - $deviation), $mean, ($mean + $deviation)) }
        @{
            Namespace = 'KeelMatrix.QueryWatch.Benchmarks'
            Type = 'RecordThroughputBench'
            Method = $method
            MethodTitle = $title
            Parameters = 'Threads=2&EventsPerThread=2000'
            FullName = "KeelMatrix.QueryWatch.Benchmarks.RecordThroughputBench.$method(Threads: 2, EventsPerThread: 2000)"
            DisplayInfo = "RecordThroughputBench.${title}: ShortRun(IterationCount=3, LaunchCount=1, WarmupCount=3) [Threads=2, EventsPerThread=2000]"
            Statistics = @{
                N = 3
                OriginalValues = $samples
                Mean = $mean
                StandardDeviation = $deviation
                ConfidenceInterval = @{ Margin = $margin }
            }
            Measurements = @(foreach ($i in 3, 2, 1) {
                @{
                    IterationMode = 'Workload'
                    IterationStage = 'Result'
                    LaunchIndex = 1
                    IterationIndex = $i
                    Operations = 2048
                    Nanoseconds = $samples[$i - 1] * 2048
                }
            })
        }
    }
    function New-Report($mean, $deviation, $margin = 218.9246719899912, $samples) {
        # The exporters need not list cases in the same order.
        @{ Benchmarks = @(
            New-Measurement ConcurrentQueueSnapshot "'ConcurrentQueue + snapshot (alternative)'" $mean $deviation $margin $samples
            New-Measurement LockList "'lock[List] + copy-on-complete (production)'" 100 0 0
        ) } | ConvertTo-Json -Depth 5 -Compress
    }
    $header = 'Method,Job,IterationCount,LaunchCount,WarmupCount,Threads,EventsPerThread,Mean,StdDev,Error'
    $lock = "'lock[List] + copy-on-complete (production)',ShortRun,3,1,3,2,2000"
    $queue = "'ConcurrentQueue + snapshot (alternative)',ShortRun,3,1,3,2,2000"
    $good = @($header, "$lock,100 ns,0 ns,0 ns", "$queue,100 ns,12 ns,218.92 ns")
    $nativeStatus = 0
    function dotnet {
        $global:LASTEXITCODE = $nativeStatus
        if ($args[0] -ne 'run' -or $args[[array]::IndexOf($args, '--job') + 1] -ne 'Short' -or
            $args[[array]::IndexOf($args, '--filter') + 1] -ne '*RecordThroughputBench.*(Threads: 2, EventsPerThread: 2000)') {
            throw "Unexpected benchmark command: $args"
        }
        $outputDir = $args[[array]::IndexOf($args, '--artifacts') + 1]
        if ($null -eq $csv) { return }
        $results = New-Item -ItemType Directory -Path "$outputDir/results"
        if ($csv -contains 'summary only') {
            Set-Content "$results/SUMMARY.md" 'No results'
        } else {
            Set-Content "$results/bench-report.csv" $csv
            if ($null -ne $json) { Set-Content "$results/bench-report-full-compressed.json" $json }
        }
    }
    $run = {
        & "$PSScriptRoot/../bench/Run-Benchmarks.ps1" -ArtifactsRoot $directory -Ci -Threads 2 -Job Short -MaxStdevPct 12 -CoolDownSec 0
    }
    $csv = $good
    $json = New-Report 100 12
    Assert-Status 'At 12%' 0 $run
    # BenchmarkDotNet omits the StdDev column for an entirely constant group.
    $csv = @(($header -replace ',StdDev', ''), "$lock,100 ns,0 ns", "$queue,100 ns,0 ns")
    Assert-Status 'Missing deviation column with nonzero variation' 1 $run
    $json = New-Report 100 0 0
    Assert-Status 'All samples constant with no deviation column' 0 $run
    $above = New-Report 250000 30004 547384.6548656414
    $at = New-Report 250000 30000 547311.679974978
    $csv = @($header, $good[1], "$queue,250.0 μs,30.00 μs,547.38 μs")
    $json = $above.Replace('"StandardDeviation":30004', '"StandardDeviation":30000')
    Assert-Status 'Sample deviation above 12% reported as exactly 12%' 1 $run
    $json = $above.Replace('"Mean":250000', '"Mean":250040')
    Assert-Status 'Reported mean hides excess variation' 1 $run
    $json = $at
    Assert-Status 'CSV error from above 12% paired with JSON at 12%' 1 $run
    $csv = @($header, $good[1], "$queue,250.0 μs,30.00 μs,547.31 μs")
    $json = $above
    Assert-Status 'CSV error at 12% paired with JSON above 12%' 1 $run
    $json = $at.Replace('[220000,250000,280000]', '[219996,250000,280004]')
    Assert-Status 'Samples contradict the reported deviation' 1 $run
    $json = $at.Replace('[220000,250000,280000]', '[0,0,0]')
    Assert-Status 'All zero samples with positive mean' 1 $run
    $json = $at.Replace('"Nanoseconds":573440000', '"Nanoseconds":573448192')
    Assert-Status 'Workload results disagree with original values' 1 $run
    $csv = @($header, $good[1], "$queue,250.0 μs,30.01 μs,547.41 μs")
    $json = New-Report 250046.875 30006 547414.3009149734 @(220041.25,250046.875,280052.5)
    Assert-Status 'Contradictory excess fails before the threshold verdict' 1 $run
    $json = New-Report 250000 30010 547494.1172016363
    Assert-Status 'Rounded deviation agrees but CSV error is too low' 1 $run
    $csv = @($header, $good[1], "$queue,250.0 μs,30.01 μs,547.49 μs")
    $json = New-Report 250046.875 30005.625 547414.3009149734
    Assert-Status 'Rounded deviation agrees but CSV error is too high' 1 $run
    $csv = @($header, $good[1], "$queue,210.7 μs,2.35 μs,42.91 μs")
    $json = New-Report 210684.83072916666 2352.0383361440704 42909.93510401877 @(212773.14453125,208136.9140625,211144.43359375)
    Assert-Status 'Unsorted asymmetric samples with fractional statistics' 0 $run
    # CSV cells, full mean, sample deviation and confidence margin in ns, expected exit.
    foreach ($test in @(
        ,@('250.0 μs,30.00 μs,547.38 μs', 250000, 30004, 547384.6548656414, 4)
        ,@('250.0 μs,30.00 μs,547.31 μs', 250000, 30000, 547311.679974978, 0)
        ,@('250.0 μs,30.00 μs,547.29 μs', 250000, 29999, 547293.4362523122, 0)
        ,@('250.0 μs,30.01 μs,547.41 μs', 250049, 30005.5, 547412.0204496401, 0)
        ,@('250.0 μs,30.01 μs,547.41 μs', 250046.875, 30005.625, 547414.3009149734, 0)
        ,@('250.0 μs,30.01 μs,547.49 μs', 250000, 30010, 547494.1172016363, 4)
        ,@('477.0 us,123.74 us,"2,257.48 μs"', 477000, 123740, 2257478.2426701263, 4)
        ,@('576.8 μs,116.39 µs,"2,123.39 us"', 576800, 116390, 2123386.8810762563, 4)
        ,@('"1,155.1 μs",138.612 us,2.5288 ms', 1155100, 138612, 2528798.886156388, 0)
        ,@('"1,155.1 μs",138.613 us,2.5288 ms', 1155100, 138613, 2528817.129879054, 4)
        ,@('1 ms,119999 ns,2.1892 ms', 1000000, 119999, 2189228.4761772463, 0)
        ,@('1 ms,120001 ns,2.1893 ms', 1000000, 120001, 2189264.9636225775, 4)
        ,@('1 s,120 ms,2.19 s', 1000000000, 120000000, 2189246719.8999124, 0)
        ,@('1 s,120 ms,2.19 s', 1000000000, 120000001, 2189246738.143635, 4)
        ,@('1 s,121 ms,2.21 s', 1000000000, 121000000, 2207490442.565745, 4)
    )) {
        $csv = @($header, $good[1], "$queue,$($test[0])")
        $json = New-Report $test[1] $test[2] $test[3]
        Assert-Status "$($test[0]) from $($test[1]) ± $($test[2]) ns" $test[4] $run
    }
    $json = New-Report 100 12
    foreach ($invalid in '', 'NaN', '-1 ns', '1 kg', '218.93 ns', '218.91 ns', '218.92 μs') {
        $csv = @($header, $good[1], "$queue,100 ns,12 ns,$invalid")
        Assert-Status "Invalid CSV error '$invalid'" 1 $run
    }
    foreach ($invalid in '0 ns,0 ns', '-1 ns,0 ns', '1 ns,-1 ns', 'NA,NA', '1 ns,', '1 ns,NaN',
        '5,2', '1 ms,1 kg', '"1,2.3 us",1 us', '1,155.1 us,1 us', '"12 us,1 us') {
        $csv = @($header, $good[1], "$queue,$invalid,218.92 ns")
        Assert-Status "Invalid timing $invalid" 1 $run
    }
    foreach ($csv in @(
        $null
        'summary only'
        ''
        $header
        ,$good[0..1]
        ,($good + $good[2])
        ,($good -replace 'StdDev','Mean')
        ,($good -replace ',Error$',',Other')
        ,($good -replace ',Error$',',Error,Error')
        ,($good -replace 'ShortRun','DefaultJob')
        ,($good -replace ',3,1,3,',',2,1,3,')
        ,($good -replace ',2,2000,',',16,2000,')
        ,($good -replace '2000','200')
    )) {
        Assert-Status 'Missing or invalid benchmark results' 1 $run
    }
    $csv = $good
    $valid = New-Report 100 12
    foreach ($json in $null, '', '{', '{}', '{"Benchmarks":[]}', '[]', "$valid{}") {
        Assert-Status 'Missing or malformed full JSON' 1 $run
    }
    foreach ($key in 'Method','MethodTitle','Namespace','Type','FullName','Parameters','DisplayInfo','Statistics','Measurements') {
        $report = $valid | ConvertFrom-Json
        $report.Benchmarks[0].$key = 'Other'
        $json = $report | ConvertTo-Json -Depth 5
        Assert-Status "Mismatched JSON $key" 1 $run
    }
    foreach ($field in 'N','OriginalValues','Mean','StandardDeviation','ConfidenceInterval') {
        $report = $valid | ConvertFrom-Json -AsHashtable
        $report.Benchmarks[0].Statistics.Remove($field)
        $json = $report | ConvertTo-Json -Depth 5
        Assert-Status "Missing JSON $field" 1 $run
    }
    foreach ($invalidNumber in 'null','false','[]','"12"','"NaN"','NaN','"Infinity"','1e500','-1') {
        foreach ($field in 'Mean','StandardDeviation','Margin','Operations','Nanoseconds') {
            $json = $valid -creplace ('"{0}":\d+(?:\.\d+)?' -f $field), ('"{0}":{1}' -f $field, $invalidNumber)
            Assert-Status "Invalid $field $invalidNumber" 1 $run
        }
    }
    foreach ($field in 'Operations','LaunchIndex','IterationIndex','IterationMode','IterationStage','Nanoseconds') {
        $report = $valid | ConvertFrom-Json -AsHashtable
        $report.Benchmarks[1].Measurements[0].Remove($field)
        $json = $report | ConvertTo-Json -Depth 5
        Assert-Status "Missing workload $field for zero deviation" 1 $run
    }
    $items = ($valid | ConvertFrom-Json).Benchmarks
    foreach ($json in @(
        ($valid.Replace('"Mean":100', '"Mean":0'))
        ($valid.Replace('"Mean":100', '"Mean":100,"Mean":100'))
        ($valid.Replace('"StandardDeviation":12', '"StandardDeviation":12,"StandardDeviation":12'))
        ($valid.Replace('"Margin":0', '"Margin":0,"Margin":0'))
        ($valid.Replace('"Margin":0', '"Other":0'))
        ($valid.Replace('"IterationIndex":3', '"IterationIndex":2'))
        ($valid.Replace('"LaunchIndex":1', '"LaunchIndex":2'))
        ($valid.Replace('"Operations":2048', '"Operations":0'))
        ($valid.Replace('"IterationStage":"Result"', '"IterationStage":"Warmup"'))
        ($valid.Replace('"N":3', '"N":2'))
        ($valid.Replace('"OriginalValues":[88,100,112]', '"OriginalValues":[88,100]'))
        (New-Report 200 12)
        (New-Report 100 11)
        (@{ Benchmarks = @($items[0]) } | ConvertTo-Json -Depth 5)
        (@{ Benchmarks = $items + $items[1] } | ConvertTo-Json -Depth 5)
    )) {
        Assert-Status 'Incomplete, duplicate or inconsistent JSON' 1 $run
    }
    $json = $valid
    $nativeStatus = 37
    Assert-Status 'Runner failure with valid report' 37 $run
}

$summary = $env:GITHUB_STEP_SUMMARY
$temp = [IO.Directory]::CreateTempSubdirectory('qwatch-ci-')
try {
    $env:GITHUB_STEP_SUMMARY = $null
    Test-Audit
    Test-Benchmarks $temp.FullName
} finally {
    $env:GITHUB_STEP_SUMMARY = $summary
    $temp.Delete($true)
}
exit 0
