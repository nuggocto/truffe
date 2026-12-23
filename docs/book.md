# Truffe book

Truffe searches offline 5G NR I/Q recordings for a primary synchronization
signal (PSS) at zero carrier-frequency offset. It reports the first useful
sample and PSS identity (`N_ID_2`). It can also generate exact secondary
synchronization signal (SSS) sequences for tests. Recovering a physical cell
identity (PCI) requires SSS detection, which is outside the current receiver.

## Toolchain and workflow

- **Compiler:** Zig `0.17.1` on Linux x86_64 (`minimum_zig_version = "0.17.1"` in
  `build.zig.zon`, exact `0.17.1` pinned in `.github/workflows/ci.yml`).
- The receiver uses the Zig standard library. Tests also need Python 3 with
  its standard library. They run offline.
- **License:** Apache-2.0.

Common commands:

```sh
zig fmt --check .          # verify canonical formatting
zig build check            # compile binary and tests without emitting artifacts
zig build test             # run Zig tests, fixture checks and CLI tests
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
fixture=fixtures/independent/nid2_1_idx4096
work=$(mktemp -d)
"$bin" inspect "$fixture/capture.json"
"$bin" detect "$fixture/capture.json" > "$work/detection.json"
"$bin" compare "$fixture/truth.json" "$work/detection.json" > "$work/compare.json"
cat "$work/compare.json"
"$bin" detect "$fixture/capture.json" --format csv
```

Expect one `pss_only` candidate at sample 4096 with `n_id_2 = 1` and a score
near 1. The comparison should show one match, zero misses and zero false alarms.

`generate` creates a new directory under an existing parent. It writes
`capture.json`, `samples.cf32` and `truth.json`, then prints the capture
manifest. These examples use the same shell variables as above.

```sh
"$bin" generate "$work/burst" --kind pss --samples 8192 --start 4096 \
  --n-id-2 1 --gain-re 0.5 --gain-im 0.25
"$bin" generate "$work/quiet" --kind silence
"$bin" generate "$work/impulse" --kind impulse --start 700
"$bin" generate "$work/tone" --kind tone --tone-bin -64
"$bin" detect "$work/quiet/capture.json"
```

The burst example spells out the defaults. For an impulse, `--start` is the
index of the unit impulse. A unit complex tone uses a signed 15 kHz bin,
defaulting to 1. Options follow the path arguments. All four commands write
JSON to stdout by default and accept `--format csv`. Save JSON for `compare`.
Use `--help` for syntax and `--version` for the package and standards editions.

Exit code 0 means the command completed, including an empty result or a
comparison with misses. Code 2 indicates a command or option parsing error.
Code 1 indicates an input, generation or I/O error. Diagnostics go to stderr.

## File and report formats

Each JSON input is a separate object with required fields. All reports and
manifests use `schema_version = 1`. The CLI limits JSON inputs to 64 KiB.
The loader resolves the I/Q filename relative to the capture manifest, so
the working directory can be anywhere. It accepts a single regular filename and
rejects path separators, dot directories, symbolic links and non-regular files
such as named pipes.

```json
{
  "schema_version": 1,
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
{"schema_version":1,"sample_count":8192,"expected":{"sample_index":4096,"n_id_2":1}}
```

The JSON reports use the following fields. CSV uses the same names in the
order shown, with one header row. The capture CSV follows the field order
in the example above.

| Command | Fields after `schema_version` |
| --- | --- |
| `inspect` | `profile`, `sample_rate_hz`, `sample_count`, `energy` (sum of squared magnitudes), `peak_magnitude` |
| `detect` | `sample_count`, `candidates` (an array of the candidate objects below) |
| `compare` | `matches`, `misses`, `false_alarms`, `ambiguous` |

Each candidate contains `sample_index`, `n_id_2`, `score`, `competing_nid2`,
`competing_nid2_score` and `status`. Detection CSV repeats the schema and sample
count before each candidate's fields. An empty array gives a header alone.
All indexes count complex samples starting at zero.

`compare` checks that the two sample counts agree. One `pss_only` result
with exactly the expected index and identity counts as a match. Every
additional or incorrect accepted result counts as a false alarm. An expected
burst with no match counts as a miss. Ambiguous results count separately
and cannot satisfy an expected burst.

## Transform and detection conventions

The direct forward DFT uses `exp(-j 2πkn/N)` with no scale factor. The inverse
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

The thresholds are provisional. A best score below 0.25 produces no candidate.
At each surviving offset, the strongest other identity supplies the competing
score. If the best score is at least twice that score the status is
`pss_only`, otherwise it is `ambiguous`. Global selection takes up to eight
peaks in descending score order, breaking ties by earlier index and then
smaller identity. Selected starts must be at least 512 samples apart.
See [the peak selection decision](decisions/0001-global-peak-selection.md).

## Independent fixtures

`scripts/generate_independent_fixtures.py` implements TS 38.211 sections
7.4.2.2, 7.4.2.3, 7.4.3.1 and 5.3.1 in Python. Its shift registers generate
the signs independently of Zig. It checks every sign against packed results
from [OCUDU at 4baf4260014636f2b4adcca7eb0657cd890c0bd6](https://gitlab.com/ocudu/ocudu/-/tree/4baf4260014636f2b4adcca7eb0657cd890c0bd6/include/ocudu/phy/upper/sequence_generators)
(`BSD-3-Clause-Open-MPI`). The reference values came from the PSS and SSS
generator headers at unit amplitude with standard C++ substitutes for the
span, PCI helpers and elementwise arithmetic. The first sign is bit 126
and a set bit denotes -1. No upstream implementation is bundled.

`fixtures/reference/sync_vectors.json` holds all three PSS vectors and SSS
vectors for PCIs 0, 127 and 1007. The Python script synthesizes useful symbols
by summing occupied carriers at signed frequencies and prepends the exact
prefix. All three recordings under `fixtures/independent/` contain PSS only.

| Directory | Identity | Useful start | Gain | Samples |
| --- | --- | --- | --- | --- |
| `nid2_0_idx36` | 0 | 36 | -0.75j | 548 |
| `nid2_1_idx4096` | 1 | 4096 | 0.5 + 0.25j | 8192 |
| `nid2_2_idx719` | 2 | 719 | -0.375 + 0.625j | 1536 |

```sh
python3 scripts/generate_independent_fixtures.py --check
python3 scripts/generate_independent_fixtures.py  # rewrite the fixtures
python3 scripts/test_cli.py zig-out/bin/truffe
```

`zig build test` checks the stored fixture bytes, runs Zig unit tests and
exercises the built CLI. The CLI tests check independent timings and scores,
compare the generated samples including the prefix, and exercise negative
captures and malformed files.

### Published real-capture candidates

Two public 15 kHz SCS FR1 SigMF recordings are accessible for future real-signal
testing:

- **`catkira/py3gpp` Band n28 recording:**
  [30720KSPS_dl_signal.sigmf-meta](https://github.com/catkira/py3gpp/blob/master/examples/30720KSPS_dl_signal.sigmf-meta)
  and
  [30720KSPS_dl_signal.sigmf-data](https://raw.githubusercontent.com/catkira/py3gpp/master/examples/30720KSPS_dl_signal.sigmf-data)
  (22.1 MB, BladeRF2 + SDRangel, `ci32_le`, 763.0 MHz commercial Band n28
  downlink, 30.72 MS/s). Its companion decimation notebook reports SNR around
  -4.6 dB and decodes PCI 209 after decimation by 4 to 7.68 MS/s. The SigMF
  metadata does not explicitly document the receive antenna setup.
- **`daniestevez/jupyter_notebooks` 7.68 MS/s recording:**
  [1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-meta](https://github.com/daniestevez/jupyter_notebooks/blob/master/5G/catkira/1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-meta)
  and
  [1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-data](https://raw.githubusercontent.com/daniestevez/jupyter_notebooks/master/5G/catkira/1876954_7680KSPS_srsRAN_Project_gnb_short.sigmf-data)
  (PlutoSDR + SDRangel, `ci32_le`, 1876.954 MHz, 7.68 MS/s). The accompanying
  post notes that this lab gNB capture may have been cabled rather than
  received over the air.

Both recordings use `ci32_le` and require external format conversion (and 4:1
resampling for the 30.72 MS/s capture) before running the detector. Confirming
documented antenna provenance (or taking an authorized receive-only capture if
neither recording's RF path can be verified) remains open until the real-capture
stage. The CLI tests run only against the synthetic captures above and make no
claim about detection on either recording.

## Module layout

| File | Responsibility |
| --- | --- |
| `src/root.zig` | Profile, cell-ID arithmetic and public module exports |
| `src/complex.zig`, `src/dft.zig` | Scalar complex arithmetic, direct transforms and signed bins |
| `src/nr_sync.zig` | PSS and SSS signs, subcarrier placement, symbols, conjugates and energies |
| `src/generator.zig`, `src/iq.zig` | Deterministic waveform generation and explicit binary conversion |
| `src/pss_detector.zig` | Normalized scoring, identity margin and global peak selection |
| `src/manifest.zig`, `src/compare.zig` | Schemas, validation, report formatting and truth evaluation |
| `src/main.zig` | CLI parsing, file I/O and allocations from the command's arena |
| `build.zig`, `build.zig.zon` | Package inputs, executable, compile checks and test graph |

The core runs synchronously on borrowed slices. The caller owns the sample
buffer, templates, scratch space and result array. No DSP routine opens a
file, reads a clock or consults the evaluator.
