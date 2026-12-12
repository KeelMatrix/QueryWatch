# 🧰 Build Scripts

Helper scripts for local development and CI.  
Run from the **repo root** unless otherwise noted.

---

## 📦 What’s Here

- **`Dev-PackInstallSamples.ps1` / `.sh`** — Restore from NuGet.org, build, and **pack** the local `KeelMatrix.QueryWatch` and `KeelMatrix.QueryWatch.EfCore` packages, then restore **samples** against the locally packed feed (`./artifacts/packages`).
  → `build/Dev-PackInstallSamples.ps1` • `build/Dev-PackInstallSamples.sh`

- **`Dev-CleanPackInstallSamples.ps1` / `.sh`** — Same as above, but first **cleans** local QueryWatch packages and their local cache entries before rebuilding & packing. Ideal when iterating locally.
  → `build/Dev-CleanPackInstallSamples.ps1` • `build/Dev-CleanPackInstallSamples.sh`

The local feed is only for QueryWatch packages built from this repository. Redaction and Telemetry are always restored from NuGet.org.

- **`Update-ReadmeFlags.ps1`** — Builds the CLI and updates the README block between  
  `<!-- BEGIN:CLI_FLAGS -->` and `<!-- END:CLI_FLAGS -->` using `--print-flags-md`.  
  Writes fallback output to `docs/CLI_FLAGS.generated.md` if markers are missing.  
  → `build/Update-ReadmeFlags.ps1`

- **`Test-WebsiteMetadata.ps1`** — Checks that every packable package has one matching repository manifest entry, valid classification tags, canonical source URLs, package README/license/author metadata, and the correct `qwatch` tool type.
  → `build/Test-WebsiteMetadata.ps1`

- **`Test-PackageDependencies.ps1`** checks the packed core and adapter dependency groups. Add `-IncludeTool` to check the standalone tool as well.

- **`Test-ReleaseChecks.ps1`** exercises release validation with temporary changelog entries and altered package fixtures. Run this after packing during development while the changelog is still in draft.

- **`Test-Release.ps1`** checks the proposed tag against the project versions and one visible, finalized entry for the latest version. Use a plain `## [X.Y.Z] - YYYY-MM-DD` heading and a list of changes under each category. An empty `[Unreleased]` section may precede it. Comments and code examples cannot supply the heading. A draft or hold in the introduction or the entry blocks release.

  From a clean checkout, restore from NuGet.org with an empty `NUGET_PACKAGES` directory. Build in Release and pack all three projects with symbols into `artifacts/packages`. Keep the build outputs in place. The check compares each packed library, tool file and symbol with its matching output and verifies the bundled Telemetry DLL against the public 0.1.1 .NET 8 SHA-256. When changing the tool pin, verify the new DLL against NuGet.org and update the digest with the dependency check.

  After finalizing the notes, run `pwsh -NoProfile -File build/Test-Release.ps1 -Tag vX.Y.Z` with the intended version. The tag workflow runs the same check before upload and authentication.
  Use plain `## [X.Y.Z] - YYYY-MM-DD` headings in descending release order. An empty `## [Unreleased]` section may precede the release. Give each category in the release at least one bullet describing a change. Review the notes for accuracy before tagging.

- **`Get-CodeScanningAlerts.ps1`** — Fetches GitHub code scanning alerts for a repository, categorizes them, and writes raw, categorized, and summary JSON outputs under `build/artifacts/security` by default.  
  → `build/Get-CodeScanningAlerts.ps1`

> PowerShell (`.ps1`) and Bash (`.sh`) variants are provided to support cross-platform workflows.

---

## ⚡ Quick Tasks

### Pack libs and restore samples (fast path)

#### Windows / PowerShell
```powershell
pwsh -NoProfile -File build/Dev-PackInstallSamples.ps1
```

#### Linux / macOS
```bash
bash build/Dev-PackInstallSamples.sh
```

The scripts restore/build/pack QueryWatch and then restore samples with `samples/NuGet.config`.

---

### Clean old local packages, repack, restore samples

```powershell
pwsh -NoProfile -File build/Dev-CleanPackInstallSamples.ps1
```

```bash
bash build/Dev-CleanPackInstallSamples.sh
```

---

### Refresh CLI flags in README

```powershell
./build/Update-ReadmeFlags.ps1
```

---

### Export code scanning alerts

```powershell
./build/Get-CodeScanningAlerts.ps1
```

Optional parameters:

- `-Repo <owner/name>`  
  Explicit GitHub repository to query. If omitted, the script tries `gh repo view`, then falls back to the `origin` git remote.

- `-State <open|dismissed|fixed|all>`  
  Alert state filter. Default: `open`.

- `-OutputRoot <path>`  
  Output directory for generated files. Default: `build/artifacts/security` under the repo root.

Examples:

```powershell
./build/Get-CodeScanningAlerts.ps1 -Repo KeelMatrix/QueryWatch
./build/Get-CodeScanningAlerts.ps1 -State all
./build/Get-CodeScanningAlerts.ps1 -OutputRoot .\build\artifacts\security
```

Outputs:

- `*.raw.json` — raw GitHub API alert payloads
- `*.categorized.json` — normalized alert records with category and triage metadata
- `*.summary.json` — aggregate counts, top files/rules, and recommended triage buckets

Prerequisites:

- GitHub CLI (`gh`) installed
- `gh auth login` completed
- `git` available

---

## 🧩 Prerequisites

- **.NET SDK 8.x+** → check via:
  ```bash
  dotnet --info
  ```
  See: `docs/DEV.md`

---

## 📁 Conventions

- Artifacts are written to `./artifacts` (subfolders: `packages/`, `benchmarks/`, etc).  
  See: `build/Dev-PackInstallSamples.ps1` or `bench/README.md`.

---
