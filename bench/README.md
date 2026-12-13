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

The [CI workflow](../.github/workflows/ci.yml) runs both methods in four Short jobs covering 1 and 2 threads together, then 4, 8 and 16 threads separately. Each CSV row must have a positive mean and a nonnegative standard deviation. The check compares the two durations in the same units before rounding the displayed percentage. A ratio above 12% fails the job. Exactly 12% passes.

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
