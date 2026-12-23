# Changelog

## [0.1.0]

Truffe searches offline 5G NR captures for PSS timing and carrier-frequency
offset, then checks 336 SSS hypotheses per accepted PSS identity. It
reports up to eight candidates. Weak, ambiguous or incomplete evidence
leaves the PCI unset.

- Use `generate`, `inspect`, `detect` and `compare` with JSON or CSV reports.
  The converter handles raw SDR files and checks single-channel SigMF metadata.
  Only the evaluator needs ground truth.
- The release fixes the FR1 Case A profile at 7.68 MS/s, 15 kHz spacing,
  normal CP and a 512-point FFT under TS 38.211 and TS 38.213 Release 17
  v17.11.0. It uses schema v3, `cf32_le` samples and a 16 MiB I/Q limit.
- Both synchronization scores must reach 0.15 and beat the other identity
  by at least 2×. PSS and SSS energy floors are 1e-12 and 5.12e-10.
  The seven-point CFO grid spans ±7,500 Hz. Tests pin these settings,
  the profile and all 31 independent fixture files.
- The direct and FFT searches agree within the [documented tolerances](docs/book.md#release-profiling).
  The optional Vaxis demo replays the search and exports HTML snapshots.
  The headless tools need only Zig 0.17.1.
- Held-out PCI recovery reached 149/189 at 5 ms and 154/189 at 20 ms.
  Both searches missed every −10 dB trial. At 0 dB the six- and eight-tap
  channels fell below the PSS gate. Truffe has no channel equalizer.
- Published recordings yielded PCI 1007 twice and PCI 1 fourteen times.
  The [book](docs/book.md#real-sdr-recordings) documents their provenance.
  Timings cover offline searches on preloaded samples. Truffe does no live
  SDR processing or PBCH decoding.
