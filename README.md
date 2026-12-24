# Truffe

Truffe 1.0.0 finds 5G NR cells in recorded I/Q samples and decodes the
broadcast master information block (MIB). It locates the primary
synchronization signal (PSS), estimates carrier-frequency offset (CFO)
and uses the secondary signal (SSS) to recover a candidate physical cell
identity (PCI). Cells can reuse a PCI, so it cannot identify an operator.

![Truffe terminal demo showing PSS correlation, CFO convergence, 336 SSS hypotheses and PCI lock](docs/tui-demo.gif)

Run the interactive terminal demo locally on Linux with
`zig build demo -Dtui=true -Doptimize=safe` (fetches Vaxis), or try the
zero-import WebAssembly receiver in your browser at
[truffe.nuggocto.com](https://truffe.nuggocto.com).

The receiver supports two FR1 profiles from 3GPP TS 38.211 and TS 38.213
Release 17, v17.11.0. Both expect a centered SS/PBCH block (SSB) and
normal cyclic prefixes. The receiver searches seven CFOs and refines each
retained peak. Use `--equalize` to estimate the channel from PSS before
scoring SSS. The PBCH decoder follows TS 38.212 and checks CRC-24C.

| SSB pattern | Spacing | Sample rate | CFO grid |
| --- | ---: | ---: | ---: |
| Case A (default) | 15 kHz | 7.68 MS/s | ±7,500 Hz |
| Case C | 30 kHz | 15.36 MS/s | ±15,000 Hz |

Use `--profile 30khz` with `generate`, `capture` or `convert` for Case C.
`inspect`, `detect` and `decode` read the profile from `capture.json`.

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

## Decode a broadcast without an SDR

Generate a Case C block with system frame number (SFN) 642, then run
the same decoder on a simulated ADC capture. Give each capture its own
new directory. Both decode reports should show PCI 127, SFN 642 and
`crc_ok: true`.

```sh
work=$(mktemp -d)
bin=./zig-out/bin/truffe
"$bin" generate "$work/cell" --profile 30khz --kind ssb --sfn 642
"$bin" decode "$work/cell/capture.json"
zig build capture -Doptimize=safe -- "$work/rx" --simulate --profile 30khz --sfn 642
"$bin" decode "$work/rx/capture.json" --equalize
```

For [receive-only capture](docs/book.md#receive-only-sdr-capture), pipe
I/Q pairs to `--stdin` and specify the format and sample rate. Truffe
processes the completed file offline. It cannot transmit or decode SIBs.

For a browser or Bun, `zig build wasm -Doptimize=small` writes
`zig-out/bin/truffe.wasm`. The [WebAssembly receiver](docs/book.md#webassembly-receiver)
needs no host imports and accepts up to 16,384 complex samples per call.

## Run the studies and benchmarks

`plots:check` reruns the plotted trials and checks all four SVGs byte for byte.
Timings vary by machine, so the benchmark plot reads a [saved
snapshot](docs/plots/benchmark_snapshot.zon). Redraw the plots with
`zig build plots -Doptimize=safe`.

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

The [decoded MIBs](docs/book.md#mibs-from-the-three-recordings) show SFNs
642 and 644 on Golden Sniffer, 750 and 752 on Orange, and 584 and 586 on
Vodafone. Each pair advanced by two frames in 20 ms.

The receiver keeps up to eight candidates per search. Consecutive slices
exposed all 14 occasions in the second file. The [outdoor n78
measurements](docs/book.md#outdoor-n78-recordings-in-murcia) list every
retained candidate and give commands to reproduce both 30 kHz results.
The [15 kHz capture instructions](docs/book.md#reproduce-the-measurements) include downloads,
checksums, frequency shifts and sample-rate conversion.

## CPU measurements

Median wall / process CPU time in milliseconds per 20 ms Case A capture on an
Intel Core Ultra 9 288V, x86_64 Linux, Zig 0.17.1. The direct search ran
five timed trials and each FFT search ran 25.

| Mode | Capture | Direct | Scalar FFT | SIMD FFT, 4 lanes |
| --- | --- | ---: | ---: | ---: |
| safe | SSB | 1101.77 / 1097.43 | 29.51 / 29.40 | 13.47 / 13.41 |
| safe | Noise | 1100.98 / 1097.23 | 29.37 / 29.29 | 13.40 / 13.36 |
| fast | SSB | 1113.91 / 1098.04 | 30.78 / 30.32 | 14.42 / 14.20 |
| fast | Noise | 1113.58 / 1097.99 | 30.67 / 30.22 | 14.34 / 14.14 |

The [Case C benchmark](docs/book.md#case-c-timing-at-30-khz) used twice
as many samples. Its safe SIMD search took 29.37 ms for a 20 ms SSB
capture. These timings exclude file I/O and initialization.
The [profiling notes](docs/book.md#release-profiling) separate I/O, search,
frequency refinement and SSS scoring.

![Wall and CPU medians for direct, scalar FFT and SIMD FFT detection](docs/plots/benchmark.svg)

[Receiver book](docs/book.md) · [Changelog](CHANGELOG.md) ·
[Design decisions](docs/decisions/) · [Apache-2.0 license](LICENSE)
