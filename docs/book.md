# Truffe book

Truffe is an offline 5G NR synchronization-signal receiver written in Zig. Given
a metadata manifest and a file of complex baseband I/Q samples, it searches for
primary synchronization signals (PSS), estimates timing and carrier-frequency
offset (CFO), extracts the secondary synchronization signal (SSS), and reports
candidate physical cell identities (PCI) with quantitative evidence.

## Toolchain and workflow

- **Compiler:** Zig `0.17.1` on Linux x86_64 (`minimum_zig_version = "0.17.1"` in
  `build.zig.zon`, exact `0.17.1` pinned in `.github/workflows/ci.yml`).
- **Dependencies:** Standard library only at the start.
- **License:** Apache-2.0.

Common commands:

```sh
zig fmt --check .          # verify canonical formatting
zig build check            # compile binary and tests without emitting artifacts
zig build test             # run all unit tests
zig build                  # build debug binary into zig-out/bin/truffe
zig build run -- --help    # run CLI directly
zig build -Doptimize=safe  # safety-checked optimized build
zig build -Doptimize=fast  # unchecked optimized build for benchmarks
```

For local convenience, `mise.toml` exposes the same commands as tasks (mise is
used strictly as a task runner here, not to manage tool versions):

```sh
mise tasks                 # list available local tasks
mise run fmt               # format Zig source files
mise run fmt:check         # check formatting
mise run check             # compile check
mise run test              # run unit tests
mise run build             # debug build
mise run build:safe        # safety-checked release build
mise run build:fast        # unchecked release build for benchmarks
mise run run -- --help     # run the truffe CLI with arguments
mise run ci                # run fmt:check, check, test, and build:safe
```

Always report the exact optimize mode alongside any timing or CPU benchmark.

## Pinned standards and waveform profile

Truffe targets **3GPP TS 38.211** and **3GPP TS 38.213 Release 17 (v17.11.0)**.
When an external generator or library disagrees with the 3GPP text, TS 38.211
and TS 38.213 take precedence.

Initial declared profile (`fr1-15khz-7p68msps-case-a`):

| Parameter | Value |
| --- | --- |
| Frequency range | FR1 |
| Subcarrier spacing (SCS) | 15 kHz |
| Sample rate | 7.68 MS/s |
| FFT size | 512 (`7,680,000 / 512 = 15,000 Hz`) |
| Normal cyclic prefix | 40 samples on slot symbols 0 and 7; 36 samples on all other symbols |
| SSB pattern | Case A (first SSB symbol at slot symbol 2 or 8) |
| SSB span | 240 subcarriers x 4 OFDM symbols |
| PSS / SSS placement | 127 elements on SSB-local subcarriers `56..182`, PSS in symbol 0, SSS in symbol 2 |
| PSS-to-SSS useful-start offset | 1,096 samples (`512 + 36 + 512 + 36`) |
| Total SSS lookahead | 1,608 samples (`1,096 + 512`) |
| Cell ID space | 3 `N_ID_2` x 336 `N_ID_1` = 1,008 PCIs (`PCI = 3 * N_ID_1 + N_ID_2`) |

Scope excludes PBCH/MIB/SIB decoding, polar/LDPC channel coding, MIMO, beam
tracking, uplink, real-time SDR streaming, and transmission.

## Input format and boundaries

- Baseband captures consist of a small metadata manifest paired with an
  interleaved little-endian `f32` I/Q binary file (`[I0, Q0, I1, Q1, ...]`).
- The loader parses little-endian bytes explicitly instead of reinterpreting raw
  structs, caps file size at 16 MiB (a 20 ms capture is ~1.17 MiB raw, ~2.34 MiB
  as complex `f64`), and rejects truncated sample pairs, NaN/Inf values, and
  unsupported profiles.
- Captures load into a single contiguous buffer in memory. Core DSP functions
  remain synchronous, single-threaded, and pure: they borrow input slices and
  write results into caller-provided buffers.
- Ground truth lives in a separate evaluator manifest that the detector never
  reads. Synthetic generators take explicit PRNG seeds so any failure case
  replays identically.

## Independent verification and fixture plan

Testing a receiver solely against its own generator hides shared bugs in
sequence generation, DFT sign, bin order, and cyclic prefix math. Verification
stays split across three independent sources:

1. **Exact PSS and SSS sequences.** Verify all three 127-element PSS sequences
   and the 336 conditional SSS sequences directly against TS 38.211 Section
   7.4.2.2 and Section 7.4.2.3, cross-checked against an independent reference
   implementation.
2. **Independent complete-SSB I/Q fixture.** Generate a full SSB capture
   (including PBCH and DM-RS energy) from a pinned commit of the open-source
   `srsRAN_Project` or `OpenAirInterface` stack (or cross-check sequences with
   `py3gpp`). Because `srsRAN_Project` and `py3gpp` are AGPLv3 and
   OpenAirInterface uses the OAI Public License v1.1, keep third-party generated
   binaries out of this Apache-2.0 repository or commit only a reproducible
   regeneration script with the pinned upstream commit and license note.
3. **One real recorded capture.** Obtain one public or authorized receive-only
   FR1 15 kHz SCS capture (for example, a public SigMF FR1 recording from Zenodo
   or academic datasets), resample externally to 7.68 MS/s with recorded filter
   and rate settings, and run the frozen detector unchanged.

## Package layout

- `build.zig`, `build.zig.zon`: Zig package manifest and build graph (`build`,
  `run`, `check`, `test`).
- `src/root.zig`: Library root exposing profile definitions, cell-ID math, and
  future DSP modules.
- `src/main.zig`: Headless CLI (`generate`, `detect`, `inspect`, `compare`).
- `docs/book.md`: Living architecture, standards, and operational reference.
- `docs/decisions/`: Numbered architectural decision records as needed.
