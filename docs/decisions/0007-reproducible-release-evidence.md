# Reproduce release evidence from the package

## Decision

Both executables import their version through the receiver library from
`build.zig.zon`. A release test pins the expected version, profile, sizes,
schema number and detection gates. The fixture check compares regenerated
bytes with disk and checks each file against a fixed SHA-256 digest.
Changing the generator and its outputs together can no longer hide drift.

The plot tool uses the blind receiver diagnostics and the evaluator's
typed study rows. It writes SVG with fixed precision and no timestamps.
`plots:check` repeats the measurements and compares bytes without writing.
This costs two held-out sweeps in CI and keeps the headless build on the
Zig standard library.

## Timing measurements

Scheduling and CPU frequency change between runs. Keep one
[benchmark snapshot](../plots/benchmark_snapshot.zon) per release with
the machine, compiler, modes, trial counts, medians, spreads and peak RSS.
Key it to the package version so committing the evidence leaves it valid.
When refreshing it, run `bench` in `safe` and `fast`, update the numbers
and redraw the plots. CI checks the rendering. It imposes no speed target.
