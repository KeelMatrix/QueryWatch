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
    $header = 'Method,Job,IterationCount,LaunchCount,WarmupCount,Threads,EventsPerThread,Mean,StdDev'
    $lock = "'lock[List] + copy-on-complete (production)',ShortRun,3,1,3,2,2000"
    $queue = "'ConcurrentQueue + snapshot (alternative)',ShortRun,3,1,3,2,2000"
    $good = @($header, "$lock,100 ns,0 ns", "$queue,100 ns,12 ns")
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
        }
    }
    $run = {
        & "$PSScriptRoot/../bench/Run-Benchmarks.ps1" -ArtifactsRoot $directory -Ci -Threads 2 -Job Short -MaxStdevPct 12 -CoolDownSec 0
    }
    $csv = $good
    Assert-Status 'At 12%' 0 $run
    foreach ($test in @(
        ,@('477.0 us,123.74 us', 4)
        ,@('576.8 μs,116.39 µs', 4)
        ,@('"1,155.1 μs",138.612 us', 0)
        ,@('"1,155.1 μs",138.613 us', 4)
        ,@('1 ms,119999 ns', 0)
        ,@('1 ms,120001 ns', 4)
        ,@('1 s,120 ms', 0)
        ,@('1 s,121 ms', 4)
    )) {
        $csv = @($header, $good[1], "$queue,$($test[0])")
        Assert-Status $test[0] $test[1] $run
    }
    foreach ($invalid in '0 ns,0 ns', '-1 ns,0 ns', '1 ns,-1 ns', 'NA,NA', '1 ns,', '1 ns,NaN',
        '5,2', '1 ms,1 kg', '"1,2.3 us",1 us', '1,155.1 us,1 us', '"12 us,1 us') {
        $csv = @($header, $good[1], "$queue,$invalid")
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
        ,($good -replace 'ShortRun','DefaultJob')
        ,($good -replace ',3,1,3,',',2,1,3,')
        ,($good -replace ',2,2000,',',16,2000,')
        ,($good -replace '2000','200')
    )) {
        Assert-Status 'Missing or invalid benchmark results' 1 $run
    }
    $csv = $good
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
