# Truffe book

Truffe finds the first useful sample of a 5G NR primary synchronization
signal (PSS) in an offline I/Q capture. It uses the secondary synchronization
signal (SSS) to recover a candidate physical cell identity (PCI) when the
evidence is strong enough. The receiver assumes zero carrier-frequency offset
and a flat channel. Cells can reuse a PCI.

## Toolchain and workflow

- **Compiler:** Zig `0.17.1` on Linux x86_64 (`minimum_zig_version = "0.17.1"` in
  `build.zig.zon`, exact `0.17.1` pinned in `.github/workflows/ci.yml`).
- The CLI, tests and fixture generator use only Zig and its standard library.
  The tests run offline.
- **License:** Apache-2.0.

Common commands:

```sh
zig fmt --check .          # verify canonical formatting
zig build check            # compile the CLI, fixture generator and tests
zig build test             # run unit tests, fixture checks and CLI tests
zig build fixtures:check   # check stored fixture bytes without writing
zig build fixtures         # regenerate reference vectors and captures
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
mise run test              # run the same test suite
mise run fixtures:check    # verify the reference files
mise run fixtures          # regenerate the reference files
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

## Run a capture

From the repository root, build a safety-checked binary and save the report
in a separate directory.

```sh
zig build -Doptimize=safe
bin=zig-out/bin/truffe
fixture=fixtures/independent/pci127_ssb_idx4096
work=$(mktemp -d)
"$bin" inspect "$fixture/capture.json"
"$bin" detect "$fixture/capture.json" > "$work/detection.json"
"$bin" compare "$fixture/truth.json" "$work/detection.json" > "$work/compare.json"
cat "$work/compare.json"
"$bin" detect "$fixture/capture.json" --format csv
```

Expect one `candidate_pci` at sample 4096 with `n_id_2 = 1`, `n_id_1 = 42`,
PCI 127 and both scores near 1. The comparison should show one match, zero
misses and zero false alarms.

`generate` creates a new directory under an existing parent. It writes
`capture.json`, `samples.cf32` and `truth.json`, then prints the capture
manifest. These examples use the same shell variables as above.

```sh
"$bin" generate "$work/burst" --kind pss --samples 8192 --start 4096 \
  --n-id-2 1 --gain-re 0.5 --gain-im 0.25
"$bin" generate "$work/pair" --kind pss_sss --n-id-1 42
"$bin" generate "$work/block" --kind ssb --n-id-1 167 --n-id-2 1 --beta-pss sqrt2
"$bin" generate "$work/quiet" --kind silence
"$bin" generate "$work/impulse" --kind impulse --start 700
"$bin" generate "$work/tone" --kind tone --tone-bin -64
"$bin" detect "$work/quiet/capture.json"
```

The first example spells out the defaults for PSS alone. Both `pss_sss` and
`ssb` accept `--n-id-1` in 0..335 (default 42). The gain applies to the whole
burst. `--beta-pss` scales only PSS by 1 (default) or √2 (about +3 dB).
A pair leaves the intervening symbol empty. A complete block occupies 2,192
samples starting 36 samples before `--start`, including four short prefixes.

For an impulse, `--start` gives the sample index. A unit complex tone uses a
signed 15 kHz bin, defaulting to 1. Options follow the path arguments.
All four commands write JSON to stdout by default and accept `--format csv`.
Save JSON for `compare`.
Use `--help` for syntax and `--version` for the package and standards editions.

Exit code 0 means the command completed, including an empty result or a
comparison with misses. Code 2 indicates a command or option parsing error.
Code 1 indicates an input, generation or I/O error. Diagnostics go to stderr.

## File and report formats

All reports and manifests use `schema_version = 2`. The CLI rejects unknown
fields and older schema versions. JSON inputs may be up to 65,536 bytes each.
The loader resolves the I/Q filename relative to the capture manifest, so
the working directory can be anywhere. It accepts a single regular filename and
rejects path separators, dot directories, symbolic links and non-regular files
such as named pipes.

```json
{
  "schema_version": 2,
  "profile": "fr1-15khz-7p68msps-case-a",
  "sample_format": "cf32_le",
  "sample_rate_hz": 7680000,
  "sample_count": 8192,
  "iq_file": "samples.cf32"
}
```

The file contains little-endian `f32` pairs in I, Q order. Each pair takes 8
bytes. The loader caps the file at 16 MiB (2,097,152 complex samples) and
checks the count before decoding. It rejects partial pairs, non-finite
components and unsupported rates, formats, profiles or schema versions.
`inspect` and `detect` need only this manifest and its samples.

Only the evaluator reads `truth.json`. Its `expected` field holds one burst
or `null` for a negative capture.

```json
{"schema_version":2,"sample_count":8192,"expected":{"sample_index":4096,"n_id_2":1,"n_id_1":42,"pci":127}}
```

For PSS alone, omit both `n_id_1` and `pci` or set both to `null`. A PCI
requires both values, the correct identity equation and at least 1,608 samples
remaining at the expected index. All bursts require a complete useful PSS.

The JSON reports use the following fields. CSV uses the same names in the
order shown, with one header row. The capture CSV follows the field order
in the example above.

| Command | Fields after `schema_version` |
| --- | --- |
| `inspect` | `profile`, `sample_rate_hz`, `sample_count`, `energy` (sum of squared magnitudes), `peak_magnitude` |
| `detect` | `sample_count`, `candidates` (an array of the candidate objects below) |
| `compare` | `matches`, `misses`, `false_alarms`, `ambiguous` |

Each candidate contains `sample_index`, `n_id_2`, `score`, `competing_nid2`,
`competing_nid2_score`, `n_id_1`, `pci`, `sss_score`, `competing_nid1`,
`competing_nid1_score` and `status`, in that order. Detection CSV repeats the
schema and sample count before those fields. JSON nulls become empty CSV
columns. An empty array gives a header alone. All indexes count complex
samples starting at zero.

| Status | Meaning | SSS fields |
| --- | --- | --- |
| `ambiguous_pss` | PSS identity margin failed, so SSS was skipped | All null |
| `incomplete_window` | Fewer than 1,608 samples remain from the PSS useful start | All null |
| `pss_only` | The SSS window was complete but energy or score was insufficient | All null |
| `ambiguous_sss` | SSS passed the score threshold but failed the margin | Both scores and the runner-up ID, with null `n_id_1` and `pci` |
| `candidate_pci` | Both identities passed | Both IDs, the PCI and both SSS scores |

Scores must be finite and lie in [0, 1]. Each runner-up score must be at
most the winning score. The two identities in a scored pair must differ.
Candidates must be spaced at least 512 samples apart, and every status must
match the PSS/SSS thresholds, 2x margins and 1,608-sample lookahead geometry.

`compare` requires equal sample counts and evaluates candidates independently
of their order. It accepts at most one match, always at the exact sample index
and `n_id_2`. PSS-only truth accepts `pss_only` or `incomplete_window`. PCI
truth requires `candidate_pci` with the exact `n_id_1` and `pci`. If timing and
PSS identity are correct but the expected PCI is missing, a single PSS-only
result at that offset gives a miss alone. A wrong or invented PCI counts as a
false alarm and leaves a miss unless another candidate matches. Other incorrect
or extra accepted results also count as false alarms. Both ambiguous statuses
increment `ambiguous` separately and cannot satisfy the expected burst.

## Transform and detection conventions

The receiver and generator use a 512-point in-place radix-2 FFT. The
iterative decimation-in-time transform starts with bit reversal and uses
256 precomputed complex twiddle factors. Tests compare both directions
against a direct DFT at lengths 1, 2, 4, 8, 16 and 512.

The forward transform uses `exp(-j 2πkn/N)` with no scale factor. The inverse
uses `exp(+j 2πkn/N) / N`. At the declared placement, SSB-local subcarrier
120 is the SS reference at DC. The 127 PSS or SSS signs on subcarriers
56 through 182 occupy signed bins -64 through +62. Use `(k - 120) mod 512`
for SSB-local `k`. Sequence elements 0, 63, 64 and 126 land at array indexes
448, 511, 0 and 62.

Each PSS template holds the 512 useful samples. Parseval gives energy
`127 / 512` before gain. The generator copies the last 36 useful samples
immediately before the useful start for the Case-A occasion. For a useful
start of 4096 the prefix spans 4060 through 4095. The detector searches
every complete 512-sample window, including the last possible start.
Captures shorter than a symbol yield no candidates.

For a window `x` and reference `r`, the score is
`|sum(x * conj(r))|² / (sum(|x|²) * sum(|r|²))`. The detector sums window
energy directly in `f64` once per offset for all three templates. This avoids
subtraction drift when a strong burst leaves the window. It skips non-finite
results and windows below energy `1e-12`.

The provisional PSS score threshold is 0.25. At each surviving offset, the
strongest other identity supplies the competing score. Global selection takes
up to eight peaks in descending score order, breaking ties by earlier index
and then smaller identity. Selected starts must be at least 512 samples apart.
See [the peak selection decision](decisions/0001-global-peak-selection.md).

Only selected PSS peaks that score at least twice as high as their runner-up
go on to SSS. Starting 1,096 samples after each useful PSS start, the
receiver copies 512 samples, transforms them and collects the 127 sync bins
in order, 448..511 then 0..62. It sums energy only over these bins so PBCH
sidebands cannot pass the energy gate. The minimum is `5.12e-10`, equivalent
to `1e-12` in the time domain under the unscaled FFT.

For each of 336 possible `n_id_1` values at the selected `n_id_2`, the score
is `|sum(y[n] * d_sss[n])|² / (127 * sum(|y[n]|²))`. The squared magnitude
makes the result insensitive to a common phase rotation of SSS relative
to PSS. Each of three shifts of the first sign sequence serves 112 shifts
of the second. Equal scores favor the smaller identity. The provisional
minimum score is 0.25 and the winner must score at least twice the runner-up.
See [the SSS search decision](decisions/0002-sss-after-peak-selection.md).

## Independent fixtures

`tools/generate_independent_fixtures.zig` imports only `std`. It generates
PSS and SSS with seven-bit shift registers and checks every reference sign
from [OCUDU at 4baf4260014636f2b4adcca7eb0657cd890c0bd6](https://gitlab.com/ocudu/ocudu/-/tree/4baf4260014636f2b4adcca7eb0657cd890c0bd6/include/ocudu/phy/upper/sequence_generators)
(`BSD-3-Clause-Open-MPI`). The reference values came from the PSS and SSS
generator headers at unit amplitude with standard C++ substitutes for the
span, PCI helpers and elementwise arithmetic. The first sign is bit 126
and a set bit denotes -1. No upstream implementation is bundled.

`fixtures/reference/sync_vectors.json` holds all three PSS vectors and SSS
vectors for PCIs 0, 127 and 1007. The tool sums occupied carriers at signed
frequencies directly and copies the last 36 useful samples into each prefix.
The original PSS recordings retain their sample bytes.

The four full blocks follow [TS 38.211 sections 5.2.1, 7.3.3, 7.4.1.4 and 7.4.3](https://www.etsi.org/deliver/etsi_ts/138200_138299/138211/17.11.00_60/ts_138211v171100p.pdf).
They use SSB index zero and half-frame zero. Symbols 1 and 3 use all 240
subcarriers. Symbol 2 carries PBCH on 0..47 and 192..239 alongside SSS.
The DM-RS comb occupies 144 resource elements at `k = 4m + (PCI mod 4)`.
The remaining 432 carry QPSK symbols from an all-zero coded bit stream
scrambled with the PCI-seeded Gold sequence. These blocks exercise the full
resource grid without channel coding or a decodable MIB.

Every complete-SSB 4x240 resource-element grid (PSS, SSS, 144 DM-RS pilots,
432 PBCH QPSK symbols and guard zeros) is also cross-checked against SHA-256
digests produced by compiling OCUDU's upstream C++ sequence and Gold-PRG
headers (`pss_sequence_generator.h`, `sss_sequence_generator.h`,
`pseudo_random_generator_initializers.h`,
`pseudo_random_generator_sequence.h`) at commit
`4baf4260014636f2b4adcca7eb0657cd890c0bd6` with `zig c++`, matching the
synthesized time-domain `samples.cf32` files to within `7.5e-9` per `f32`
component.

| Directory | Expected status | Gain | PSS scale | Samples |
| --- | --- | --- | --- | --- |
| `nid2_0_idx36` | `incomplete_window` | -0.75j | 1 | 548 |
| `nid2_1_idx4096` | `pss_only` | 0.5 + 0.25j | 1 | 8192 |
| `nid2_2_idx719` | `incomplete_window` | -0.375 + 0.625j | 1 | 1536 |
| `pci127_pss_sss_idx4096` | `candidate_pci` | 0.5 + 0.25j | 1 | 8192 |
| `pci127_ssb_idx4096` | `candidate_pci` | 0.5 + 0.25j | 1 | 8192 |
| `pci0_ssb_idx584` | `candidate_pci` | -0.75j | √2 | 3072 |
| `pci502_ssb_idx400` | `candidate_pci` | 0.6 - 0.3j | √2 | 3072 |
| `pci1007_ssb_idx1132` | `candidate_pci` | -0.375 + 0.625j | 1 | 4096 |

`zig build test` verifies every fixture byte, runs a noiseless detector sweep
over all 1,008 PCIs and drives the CLI in temporary directories. The CLI
tests compare generated samples including prefixes against the independent
recordings within `1e-9` per component. They also cover missing and ambiguous
evidence, negative signals, malformed files and report formats.

### Real-capture notes

- **Accessible 15 kHz SCS SDR recording (`daniestevez/jupyter_notebooks`):**
  [1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-meta](https://github.com/daniestevez/jupyter_notebooks/blob/master/5G/catkira/1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-meta)
  and
  [1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-data](https://raw.githubusercontent.com/daniestevez/jupyter_notebooks/master/5G/catkira/1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-data)
  are directly downloadable (PlutoSDR + SDRangel, `ci32_le`, 1876.954 MHz,
  7.68 MS/s, 15 kHz SCS). The accompanying post notes that this srsRAN gNB
  recording may have been cabled rather than received over an antenna.
- **Public over-the-air Zenodo SigMF datasets:** Published OTA datasets such as
  COSMOS sb1 (`10.5281/zenodo.24614611`, bands n41/n77/n78), Universidad de
  Murcia Vodafone (`10.5281/zenodo.15966589`, band n78), and Sni5Gect
  (`10.5281/zenodo.15601773`, band n78) document real SDR captures, but target
  mid-band TDD carriers (30 kHz SCS) rather than 15 kHz SCS.

The CLI tests run only against the synthetic captures above and make no claim
about detection on any external recording.

## Module layout

| File | Responsibility |
| --- | --- |
| `src/root.zig` | Profile, cell-ID arithmetic and public module exports |
| `src/complex.zig`, `src/dft.zig` | Scalar complex arithmetic, direct transforms and signed bins |
| `src/fft.zig` | Fixed-size in-place radix-2 forward and inverse transforms |
| `src/nr_sync.zig` | PSS and SSS signs, subcarrier placement, symbols, conjugates and energies |
| `src/generator.zig`, `src/iq.zig` | Deterministic waveform generation and explicit binary conversion |
| `src/pss_detector.zig` | PSS scoring and peak selection, OFDM extraction and SSS identification |
| `src/manifest.zig`, `src/compare.zig` | Schemas, validation, report formatting and truth evaluation |
| `src/main.zig` | CLI parsing, file I/O and allocations from the command's arena |
| `tools/generate_independent_fixtures.zig` | Independent reference vectors, carrier sums and byte checks |
| `tests/cli_test.zig` | Integration tests against the built CLI |
| `build.zig`, `build.zig.zon` | Package inputs, executable, compile checks and test graph |

The core runs synchronously on borrowed slices. The caller owns the sample
buffer, templates, scratch space and result array. No DSP routine opens a
file, reads a clock or consults the evaluator.
