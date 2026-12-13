// Copyright (c) KeelMatrix

using BenchmarkDotNet.Running;

var summaries = BenchmarkSwitcher.FromAssembly(typeof(Program).Assembly)
    .Run(args.Length == 0 ? ["--filter", "*"] : args);

return summaries.Any() && summaries.All(summary =>
    !summary.HasCriticalValidationErrors && summary.Reports.Length > 0 &&
    summary.Reports.All(report => report.Success)) ? 0 : 1;
