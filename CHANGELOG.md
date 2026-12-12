# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

### Changed

- The core library accepts compatible `KeelMatrix.Telemetry` patches from 0.1.1 up to, but excluding, 0.2.0.
- The .NET 8 adapter requires the matching core version and now uses EF Core 8.0.34 and `Microsoft.Extensions.Caching.Memory` 10.0.14 as minimums.

### Security

- Raised the .NET Standard 2.0 core minimum for `System.Text.Json` from 10.0.12 to 10.0.16.
- Updated the non-packable provider smoke tests to MySqlConnector `2.6.1` and System.Security.Cryptography.Pkcs `10.0.16`, resolving GHSA-473q-m89c-ghf8, GHSA-846f-f764-76mx, and GHSA-2fmv-rv2c-59x7.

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
