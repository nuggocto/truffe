# Changelog

## [1.0.0]

- FR1 Case C adds 30 kHz spacing at 15.36 MS/s, 44/36-sample normal
  cyclic prefixes and a ±15 kHz CFO grid. Case A and Case C share the
  same normalized PSS templates. Three independent 30 kHz captures
  cross-checked against OCUDU bring the fixture set to 40 pinned files.
  The [held-out study](docs/book.md#case-c-recovery-at-30-khz) recovered
  151/189 PCIs with zero wrong PCIs and 0/100 noise false alarms.
- In commercial [outdoor n78 recordings from Murcia](docs/book.md#outdoor-n78-recordings-in-murcia),
  the strongest Orange PCI 793 and Vodafone PCI 690 pairs each repeated
  at 20.000 ms.
- `--equalize` uses the PSS channel estimate to equalize SSS with
  `ma3_mmse`. At 0 dB with known timing and CFO, SSS recovery rose from
  1/7 to 7/7 on `dense6` and from 2/7 to 7/7 on `dense8`. Blind search
  still missed the PSS gate on both channels.
- `generate --kind ssb --sfn N` encodes an FR1 PBCH/MIB under 3GPP
  TS 38.211 and TS 38.212. `truffe decode` uses CRC-aided Polar list
  decoding (CA-SCL, L=8) and checks CRC-24C. [Recorded broadcasts](docs/book.md#mibs-from-the-three-recordings)
  yielded SFNs 642 and 644 for Golden Sniffer (PCI 1007), 750 and 752
  for Orange n78 (PCI 793), and 584 and 586 for Vodafone n78 (PCI 690).
  Re-encoding the first Golden Sniffer block matched 864/864 channel bits.
- `zig build capture` runs the receive-only SDR tool in `tools/capture_sdr.zig`.
  It shares `tools/iq_pipeline.zig` with `tools/convert_capture.zig`.
  `--stdin` reads `cu8`, `cs8`, `ci16_le`, `ci32_le` or `cf32_le` pairs.
  The seeded `--simulate` ADC supports the first three formats.
- `zig build wasm` builds [the WebAssembly receiver](docs/book.md#webassembly-receiver)
  from `src/wasm.zig` for `wasm32-freestanding`. The module has no host
  imports and takes about 111 KiB in `small` mode. The Case A and Case C
  examples produced byte-identical JSON in WebAssembly and native Zig.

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
