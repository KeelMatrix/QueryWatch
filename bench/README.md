# Benchmarks

This folder contains all **performance benchmarks** for the QueryWatch repo.  
We use [BenchmarkDotNet](https://benchmarkdotnet.org/) to compare the production lock and list with an alternative concurrent queue. Each thread records 2,000 events with SQL text capture disabled.

---

## How to Run

Run the PowerShell script from the repo root:

```powershell
pwsh -NoProfile -File bench/Run-Benchmarks.ps1
```

This will:

- Discover all `*.Benchmarks.csproj` under `bench/` (the same folder as this file).
- Build and run them in **Release** for `.NET 8.0`.
- Export CSV / JSON / Markdown reports into `artifacts/benchmarks/<timestamp>/` at the repo root.

---

## Common Use Cases

- **Run everything (default job, net8.0):**

  ```powershell
  pwsh -NoProfile -File bench/Run-Benchmarks.ps1
  ```

- **Run the record-throughput benchmark class:**

  ```powershell
  pwsh -NoProfile -File bench/Run-Benchmarks.ps1 `
  -Filter "*RecordThroughputBench.*" `
  -Job Default `
  -Framework net8.0 `
  -CoolDownSec 0
  ```

- **Run one CI group:**

  ```powershell
  ./bench/Run-Benchmarks.ps1 -Threads 1,2 -Job Short -MaxStdevPct 12 -Ci
  ```

- **Use a shorter job (for quick iteration):**

  ```powershell
  pwsh -NoProfile -File bench/Run-Benchmarks.ps1 -Job Short
  ```

- **Check for noisy results (fail if StdDev / Mean exceeds 8%):**

  ```powershell
  pwsh -NoProfile -File bench/Run-Benchmarks.ps1 -MaxStdevPct 8
  ```

- **Generate CI summary (Markdown):**

  ```powershell
  pwsh -NoProfile -File bench/Run-Benchmarks.ps1 -Ci -MaxStdevPct 12
  ```

---

## CI checks

The [CI workflow](../.github/workflows/ci.yml) runs both methods in four Short jobs covering 1 and 2 threads together, then 4, 8 and 16 threads separately. A standard deviation above 12% of the mean fails the job. Exactly 12% passes.

The runner matches each CSV row to one result in the paired `-report-full-compressed.json` file by method and parameters. For Short runs, the three workload results per case must agree with the original samples in nanoseconds per operation. The runner recomputes the mean and sample standard deviation and rejects conflicting statistics. The mean must be positive.

CSV `Mean`, `StdDev` and `Error` must match the JSON mean, sample standard deviation and confidence interval margin at the displayed precision. BenchmarkDotNet can omit the `StdDev` column when all cases have zero deviation. Both the limit check and the summary percentage use the unrounded JSON statistics. Dividing rounded CSV values can give a different percentage.

A failed command, no matching cases, missing measurements or invalid reports also fail the check. The workflow publishes the measured rows in the job summary and uploads the underlying reports, including results that exceed the limit.

## Artifacts

Each run creates a timestamped directory under:

```
artifacts/benchmarks/<timestamp>/<ProjectName>/results/
```

Contents include:

- `.csv` (machine-readable results)  
- `.json` (structured data for tooling)  
- `.md` (GitHub-friendly report)  
- `.html` (full interactive report)  

---

## Notes

- Use `-Ci` to write `SUMMARY.md` in the timestamped directory and skip the local cooldown.
- Use `-Filter` to select individual methods or `-Threads` to require both methods for each specified thread count.
