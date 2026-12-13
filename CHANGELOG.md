# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

## [0.1.2] - 2026-12-13

### Changed

- The .NET Standard 2.0 core raises the minimum `System.Text.Json` version from 10.0.12 to 10.0.16. The .NET 8 core still uses framework JSON by default.
- Both core builds now accept `KeelMatrix.Telemetry` 0.1.x starting at 0.1.1 instead of requiring exactly 0.1.1. The standalone `qwatch` tool still bundles 0.1.1.
- `KeelMatrix.QueryWatch.EfCore` 0.1.2 requires exactly `KeelMatrix.QueryWatch` 0.1.2. The adapter now requires EF Core and EF Core Relational 8.0.34 or later and `Microsoft.Extensions.Caching.Memory` 10.0.14 or later.
- If you use HookReplay and QueryWatch together at 0.1.0, upgrade both to 0.1.2 in the same restore, including `KeelMatrix.QueryWatch.EfCore` if installed. Refresh any NuGet lock files.

## [0.1.1] - 2026-09-23

### Changed

- Updated the `KeelMatrix.Telemetry` dependency from `0.1.0` to `0.1.1`.
- Updated the `netstandard2.0` `System.Text.Json` dependency from `10.0.10` to `10.0.12`.
- Updated the EF Core adapter dependency graph from EF Core `8.0.29` to `8.0.31` and raised `Microsoft.Extensions.Caching.Memory` from `8.0.1` to `10.0.12`.

## [0.1.0] - 2026-08-12

### Added

- First public NuGet.org release of `KeelMatrix.QueryWatch` and `KeelMatrix.QueryWatch.EfCore` for N+1 detection, SQL/database performance budgets, EF Core interception, ADO.NET/Dapper instrumentation, assertions, and CI JSON summaries.
- Public `qwatch` .NET tool (`qwatch`) for query-count and SQL-duration gates, baselines, pattern budgets, and CI reporting.
- QueryWatch consumes the extracted `KeelMatrix.Redaction` and `KeelMatrix.Telemetry` 0.1.0 packages from NuGet.org; the JSON contracts remain internal and are bundled into `qwatch` rather than published separately.
