# Truffe

Truffe 0.1.0 finds 5G NR synchronization signals in recorded I/Q samples.
It locates the primary signal (PSS), estimates carrier-frequency offset
(CFO) and uses the secondary signal (SSS) to recover a candidate physical
cell identity (PCI). Cells can reuse a PCI. It cannot identify an operator.

The receiver supports two FR1 profiles from 3GPP TS 38.211 and TS 38.213
Release 17, v17.11.0. Both expect a centered SS/PBCH block (SSB) and
normal cyclic prefixes. The receiver searches seven CFOs and refines each
retained peak. Optional `--equalize` applies PSS-assisted MMSE equalization
to SSS, and `decode` recovers PBCH DM-RS timing and the Polar-coded MIB
with CRC-24C. It does no SIB decoding, LDPC coding, or live SDR streaming.

| SSB pattern | Spacing | Sample rate | CFO grid |
| --- | ---: | ---: | ---: |
| Case A (default) | 15 kHz | 7.68 MS/s | ±7,500 Hz |
| Case C | 30 kHz | 15.36 MS/s | ±15,000 Hz |

Use `--profile 30khz` with `generate` or `convert` for Case C.
`inspect` and `detect` read the profile from `capture.json`.

![PSS peaks at sample 4096. Frequency refinement reaches +3750 Hz and SSS gives PCI 127.](docs/plots/correlation.svg)

## Reproduce the result on Linux

Start in the source directory with [Zig 0.17.1](https://ziglang.org/download/)
on your path. The headless commands use only Zig and its standard library.
The tests check independent sequences, all 1,008 noiseless PCIs, capture
validation and the built CLI.

```sh
zig version
zig fmt --check .
zig build check
zig build fixtures:check
zig build test
zig build -Doptimize=safe
./zig-out/bin/truffe --version
```

Run the receiver on the independent complete SSB. Only `compare` reads
the answer. Expect one match, zero timing error and no false alarms.

```sh
(
  set -eu
  bin=./zig-out/bin/truffe
  fixture=fixtures/independent/pci127_ssb_cfo_pos3750_idx4096
  report=$(mktemp)
  trap 'rm -f "$report"' EXIT
  "$bin" inspect "$fixture/capture.json"
  "$bin" detect "$fixture/capture.json" > "$report"
  cat "$report"
  "$bin" compare "$fixture/truth.json" "$report"
)
```

Run the seeded studies and the local benchmarks. `plots:check` reruns
the plotted trials and checks all four SVGs byte for byte. It reads a
[saved benchmark](docs/plots/benchmark_snapshot.zon) because timings vary
by machine. Use `zig build plots -Doptimize=safe` to redraw them.

```sh
zig build eval -Doptimize=safe
zig build eval:20ms -Doptimize=safe
zig build eval:30khz -Doptimize=safe
zig build plots:check -Doptimize=safe
zig build bench -Doptimize=safe
zig build bench -Doptimize=safe -- --profile 30khz
zig build bench -Doptimize=fast
```

For the optional terminal demo, run `zig build demo -Dtui=true -Doptimize=safe`
in a Linux terminal. This step fetches Vaxis. Select a scenario with
`1`–`6`, reveal truth with `g` and quit with `q`.

## How often did it find the right PCI?

Each row covers nine signal-to-noise ratios (SNRs) and seven CFOs with
three trials per pair. All hits had exact timing. All three studies missed all
21 signals at −10 dB and recovered all 147 at −6 dB and above.

| Duration and spacing | PCI hits | At −8 dB | Misses | Wrong PCI | Noise false alarms |
| --- | ---: | ---: | ---: | ---: | ---: |
| 5 ms, 15 kHz | 149/189 | 2/21 | 40 | 0 | 0/30 captures |
| 20 ms, 15 kHz | 154/189 | 7/21 | 35 | 0 | 0/100 captures |
| 20 ms, 30 kHz | 151/189 | 4/21 | 38 | 0 | 0/100 captures |

The noise trials cannot rule out rare false alarms. CFO errors cover
matches only. At −8 dB the 5 ms estimate rests on just two captures.

![Held-out PCI recovery and split-half versus cyclic-prefix CFO error by SNR](docs/plots/quality.svg)

## Published SDR recordings

| Recording | Input | Candidate | Repetitions |
| --- | --- | ---: | --- |
| Golden Sniffer | 50 ms at 23.04 MS/s | PCI 1007 | 2, 20 ms apart |
| Menkuec / Estévez | 143.26 ms at 7.68 MS/s | PCI 1 | 14, about 10 ms apart |
| Orange n78, Murcia | 25 ms at 122.88 MS/s | PCI 793 | Strongest pair 20 ms apart |
| Vodafone n78, Murcia | 25 ms at 122.88 MS/s | PCI 690 | Strongest pair 20 ms apart |

The receiver keeps up to eight candidates per search. Consecutive slices
exposed all 14 occasions in the second file. The [outdoor n78
measurements](docs/book.md#outdoor-n78-recordings-in-murcia) list every
retained candidate and give commands to reproduce both 30 kHz results.
The [15 kHz capture instructions](docs/book.md#reproduce-the-measurements) include downloads,
checksums, frequency shifts and sample-rate conversion.

## CPU measurements

Median wall / process CPU time in milliseconds per 20 ms capture on an
Intel Core Ultra 9 288V, x86_64 Linux, Zig 0.17.1. The direct search ran
five timed trials and each FFT search ran 25.

| Mode | Capture | Direct | Scalar FFT | SIMD FFT, 4 lanes |
| --- | --- | ---: | ---: | ---: |
| safe | SSB | 690.29 / 684.18 | 18.86 / 18.74 | 8.96 / 8.90 |
| safe | Noise | 686.44 / 681.22 | 19.27 / 19.05 | 9.12 / 9.05 |
| fast | SSB | 701.25 / 699.05 | 19.37 / 19.31 | 9.27 / 9.25 |
| fast | Noise | 706.16 / 704.04 | 19.50 / 19.42 | 9.16 / 9.13 |

Offline throughput on preloaded buffers is not a real-time SDR claim.
The [profiling notes](docs/book.md#release-profiling) separate I/O, search,
frequency refinement and SSS scoring.

![Wall and CPU medians for direct, scalar FFT and SIMD FFT detection](docs/plots/benchmark.svg)

[Receiver book](docs/book.md) · [Changelog](CHANGELOG.md) ·
[Design decisions](docs/decisions/) · [Apache-2.0 license](LICENSE)
