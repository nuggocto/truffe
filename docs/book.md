# Truffe book

Truffe 1.0.0 finds the first useful sample of a 5G NR primary synchronization
signal (PSS) in an offline I/Q capture. It uses the secondary synchronization
signal (SSS) to recover a candidate physical cell identity (PCI) when the
evidence is strong enough. The receiver searches for carrier-frequency offset
(CFO) over ±7,500 Hz at 15 kHz subcarrier spacing or ±15,000 Hz at 30 kHz.
With `--equalize`, the receiver estimates the channel from PSS before scoring
SSS. The separate `decode` command reads the broadcast master information
block (MIB). Cells can reuse a PCI.

## Architecture

```text
I/Q acquisition                   External preprocessing
  published SDR file -----------> convert (mix, filter, decimate) --+
  receiver pipe or simulator ---> capture (same preprocessing) -----+
  independent carrier sums ----------------------------------------+
  generate (optional noise, CFO and taps) --------------------------+
                                                                   |
                         capture.json + samples.cf32 <-------------+
                                     |
                               validate and load
                                     |
Blind search                         v
              PSS over time, 3 identities and 7 CFOs
                                     |
                 global suppression, up to 8 peaks
                                     |
              refine CFO, extract SSS, test 336 identities
                                     |
Candidate reporting                  v
                                     +----> decode -> PBCH and MIB
                                     |
                        detect -> JSON or CSV scores
                                     |
Separate evaluation                  v
  truth.json -----------------> compare (JSON report only)
                                     |
                       hits, misses, errors, false alarms
```

The detector borrows one contiguous buffer and caller-owned scratch space.
It never opens the truth file. A missing or ambiguous SSS leaves the PCI
unset. The evaluator can score timing and identity separately from the
search. The optional terminal demo and the plot tool observe the same
search through the standard-library telemetry module.

The design records explain [global peak selection](decisions/0001-global-peak-selection.md),
[when to run SSS](decisions/0002-sss-after-peak-selection.md),
[CFO and calibration](decisions/0003-cfo-search-and-calibrated-thresholds.md),
[linear FFT correlation](decisions/0004-fft-correlation.md),
[SDR preprocessing](decisions/0005-real-capture-preprocessing.md),
[the optional terminal](decisions/0006-optional-vaxis-tui.md),
[release evidence](decisions/0007-reproducible-release-evidence.md),
[shared PSS templates](decisions/0008-second-profile-30khz-case-c.md),
[SSS equalization and PBCH](decisions/0009-multipath-equalization-and-pbch-mib.md),
[receive-only capture](decisions/0010-receive-only-sdr-capture.md)
and [the WebAssembly receiver](decisions/0011-webassembly-receiver-target.md).

## Toolchain and workflow

CI pins Zig `0.17.1` on x86_64 Linux. The headless tools, tests and
WebAssembly receiver use only the Zig standard library. Only the optional
terminal build fetches Vaxis. Both `truffe` and `truffe-tui` accept `-V`
and `--version` to print the package version and standards edition.

```sh
zig fmt --check .          # verify canonical formatting
zig build check            # compile the CLI, WebAssembly receiver, tools and tests
zig build test             # run unit tests, fixture checks and CLI tests
zig build wasm             # install zig-out/bin/truffe.wasm in small mode
zig build fixtures:check   # check stored fixture bytes without writing
zig build fixtures         # regenerate reference vectors and captures
zig build eval -Doptimize=safe  # run the seeded 5 ms study
zig build eval:20ms -Doptimize=safe  # run the seeded 20 ms study
zig build eval:30khz -Doptimize=safe # run 20 ms at 15.36 MS/s
zig build plots -Doptimize=safe       # regenerate docs/plots/*.svg
zig build plots:check -Doptimize=safe # compare all SVGs without writing
zig build bench -Doptimize=safe      # profile with safety checks
zig build bench -Doptimize=fast      # profile the 20 ms detector
zig build                  # build debug binary into zig-out/bin/truffe
zig build run -- --help    # run CLI directly
zig build convert -Doptimize=safe -- --help  # convert an SDR file
zig build capture -Doptimize=safe -- --help  # read a receiver pipe or simulate one
zig build -Doptimize=safe  # safety-checked optimized build
zig build -Doptimize=fast  # unchecked optimized build for benchmarks
```

Optional mise tasks run the same commands with the installed compiler.

```sh
mise tasks                 # list available local tasks
mise run fmt               # format Zig source files
mise run fmt:check         # check formatting
mise run check             # compile check
mise run test              # run the same test suite
mise run wasm              # build the WebAssembly receiver in small mode
mise run fixtures:check    # verify the reference files
mise run fixtures          # regenerate the reference files
mise run eval              # measure detection and multipath in safe mode
mise run eval:20ms         # measure 20 ms detection in safe mode
mise run eval:30khz        # run the 20 ms Case C study in safe mode
mise run plots             # redraw the four release plots
mise run plots:check       # verify the SVGs in safe mode
mise run bench:safe        # profile with safety checks
mise run bench             # profile in fast mode
mise run build             # debug build
mise run build:safe        # safety-checked release build
mise run build:fast        # unchecked release build for benchmarks
mise run run -- --help     # run the truffe CLI with arguments
mise run convert -- --help # convert an SDR file in safe mode
mise run capture -- --help # capture a bounded I/Q stream in safe mode
mise run ci                # run fmt:check, check, test, build:safe, plots:check and wasm
```

Use `safe` for safety-checked release builds. The `fast` and `small`
modes disable runtime safety checks. Record the mode with each timing.

## WebAssembly receiver

`zig build wasm` writes `zig-out/bin/truffe.wasm` for `wasm32-freestanding`.
It defaults to `-Doptimize=small` and accepts the usual optimization modes.
The 1.0.0 build in `small` mode measured 113,588 bytes (about 111 KiB)
and had zero host imports. Both `check` and `test` compile the module.
The tests also run its entry points natively. Try this example with Bun.

```sh
bun -e '
const bytes = await Bun.file("zig-out/bin/truffe.wasm").arrayBuffer()
const { module, instance } = await WebAssembly.instantiate(bytes, {})
if (WebAssembly.Module.imports(module).length) throw Error("Unexpected host imports")
const rx = instance.exports
rx.truffe_init()
const n = rx.truffe_run_synthetic(0, 8192, 4096, 127, 3750, 0, 0, 0, 0, 642, 42n)
if (!n) throw Error("Invalid capture")
const json = new Uint8Array(rx.memory.buffer, rx.truffe_json_ptr(), n)
const report = JSON.parse(new TextDecoder().decode(json))
console.log(report.version, report.candidates[0].pci, report.mib.sfn, report.mib.crc_ok)
'
```

This prints `1.0.0 127 642 true`. The JSON matched the native Zig entry
point byte for byte for this example and for Case C with PCI 793,
−12,500 Hz CFO and SFN 750.

Each instance owns one receiver. The first call initializes it automatically.
Calling `truffe_init()` again has no effect. Both run functions return
the UTF-8 byte count or zero on error. Read exactly that many bytes before
the next run. The 32 KiB JSON buffer has no terminator guarantee.

The synthetic arguments follow this order.

| Argument | Meaning |
| --- | --- |
| `profile_code` | 0 for 15 kHz Case A, 1 for 30 kHz Case C |
| `sample_count` | 512 through `truffe_max_samples()` (16,384) |
| `start_index` | Useful PSS start. Allow 36 samples before it and 2,156 starting there |
| `pci` | 0 through 1007, or `0xffffffff` for seeded unit-RMS noise alone |
| `cfo_hz` | Frequency offset in Hz |
| `snr_db`, `has_snr` | Set the flag to 1 to add noise at this SNR, 0 to omit it |
| `multipath_mode` | 0 flat, 1 mild, 2 dense6, 3 dense8 using the [study taps](#multipath-and-unequalized-sss) |
| `equalize` | 1 for PSS-assisted SSS equalization, 0 for the baseline |
| `sfn` | 0 through 1023 for a MIB, −1 for the all-zero coded stream |
| `seed` | Unsigned 64-bit integer, a BigInt in JavaScript |

The burst uses the CLI gain of 0.5 + 0.25j. The MIB uses SSB index and
half-frame zero, with `cell_barred` set to 1. At 15 and 30 kHz respectively,
`k_ssb` is 10 or 22 and `pdcch_config_sib1` is 16 or 164. The common
spacing bit matches the profile code.

For captured I/Q, check the size before copying into linear memory.
Write 512 to 16,384 complete little-endian float32 I/Q pairs at
`truffe_cf32_ptr()`, then call `truffe_run_cf32(profile_code, byte_len, equalize)`.
Non-finite samples and partial pairs fail. A synthetic run leaves the same
bytes in this buffer, so a second call can change equalization on identical I/Q.

`duration_ms` measures capture length. The 128 trace buckets retain each
maximum PSS score and its sample index. Empty buckets contain zeros.
`coarse_grid` gives seven scores in ascending CFO order for the top peak.
With no unambiguous PSS it contains zeros and `cfo_trace` is null.
`sss_spectrum` holds 336 scores in N_ID_1 order when SSS can be scored.
`mib` uses the CLI decode row for the strongest complete PCI candidate.
Check `crc_ok` before using its fields. Without a complete candidate the
row is null. A valid noise-only run still returns JSON with a measured
`max_score` and may have an empty `candidates` array.

## Explore the receiver with Rabasse

Run `mise run demo` in a Linux terminal. At 110 × 32 cells the demo shows
Rabasse, the PSS trace, frequency search, SSS scores and candidate together.
The smaller layouts give priority to the evidence and decision.

```sh
zig build demo                            # interactive, debug
zig build tui                             # install zig-out/bin/truffe-tui, debug
mise run demo -- --scenario 3             # interactive, safe
mise run tui                              # install the safe build
mise run test:tui                         # include the TUI in the debug tests
zig build check -Dtui=true                # compile all targets including the TUI
zig build test -Dtui=true -Doptimize=safe # run all tests in safe mode

fixture=fixtures/independent/pci127_ssb_idx4096
zig-out/bin/truffe-tui --capture "$fixture/capture.json" --truth "$fixture/truth.json"
zig-out/bin/truffe-tui --scenario 4 --once
zig-out/bin/truffe-tui --scenario 2 --theme light --tick 34 --cols 110 --rows 32 \
  --snapshot-html convergence.html
```

The two Zig shortcuts enable `-Dtui=true` for their own builds. The first
TUI build needs the pinned libvaxis and uucode packages. The ordinary
`zig build`, `check`, `test` and `mise run ci` paths stay dependency-free.
See the [terminal demo decision](decisions/0006-optional-vaxis-tui.md).

| Key | Generated capture | Expected observation |
| --- | --- | --- |
| 1 | Clean SSB, 8,192 samples | PCI 127 at 4096 |
| 2 | Same burst with +3,750 Hz CFO | Two close coarse scores, then refinement to about +3,750 Hz |
| 3 | 20 ms at −4 dB, +1,250 Hz CFO, seed 41027 | PCI 502 at 76800 despite a CFO error near −645 Hz |
| 4 | +3 dB, +3,750 Hz CFO, seed 51001 | PCI 127 at 36 and 153636, 20 ms apart |
| 5 | Equal-power PCI 127 and 128 at 4096 | Ambiguous PSS, no PCI |
| 6 | 20 ms of noise, seed 41027 | No retained peak |

Use the number keys or left and right arrows to switch captures. Each
selection generates samples, encodes and decodes them as `cf32_le`, then
runs the receiver once. `--capture` accepts the same manifest as `detect`.
An optional `--truth` file goes to the evaluator after the search.

Space pauses or resumes. Enter jumps to the result. Press `r` to replay,
`g` to show or hide truth, `m` to switch motion, `t` to change themes,
and `q` or Ctrl-C to exit. `--no-motion` starts with the finished result.
The automatic theme uses the terminal background, then `COLORFGBG`, then
Kanagawa Dragon. Choose `--theme dark` for Dragon or `--theme light` for
Rosé Pine Dawn. Nonempty `NO_COLOR` selects monochrome terminal output.

The 4.8-second replay advances every 100 ms. It shows the maximum PSS score
per column, the retained peaks in score order, seven coarse CFO hypotheses,
two split-half estimates and 336 SSS hypotheses. The lower cards follow
peak 1. No signal and ambiguous PSS end the replay early. A truncated
SSS window skips the SSS sweep. Search timing includes collecting the PSS
trace and excludes generation, I/O, diagnostic rescoring and playback.
Throughput describes an offline search.

Both export modes work without a terminal. `--once` prints every candidate
and measured search time. `--snapshot-html PATH` creates a new standalone
truecolor frame (refusing to overwrite an existing file or symlink) and omits
variable timings. It defaults to the final result at 110 × 32. Use `--tick`
for a specific frame, for example 12 for scanning, 25 for coarse CFO or 40 for
SSS. Set `--cols` and `--rows` to change the size.

## Pinned standards and waveform profiles

Truffe uses 3GPP TS 38.211 and TS 38.213 Release 17 (v17.11.0) for the
waveform and synchronization procedures. TS 38.212 section 7.1 specifies
[PBCH coding](#how-pbch-recovers-the-mib). The standards take precedence
over external reference implementations.

Select the FR1 waveform with `--profile` on `generate`, `capture` or `convert`.
All three accept the short spelling or the full name and default to `15khz`.
The manifest requires the full name and matching sample rate. The CLI
and terminal receiver read both from `capture.json`.

| Parameter | Case A | Case C |
| --- | --- | --- |
| CLI alias | `15khz` | `30khz` |
| Manifest name | `fr1-15khz-7p68msps-case-a` | `fr1-30khz-15p36msps-case-c` |
| Subcarrier spacing (SCS) | 15 kHz | 30 kHz |
| Sample rate (Fs) | 7.68 MS/s | 15.36 MS/s |
| Normal CP, long | 40 samples on symbols 0 and 7 | 44 samples on symbol 0 |
| Normal CP, short | 36 samples | 36 samples |
| 14-symbol slot | 7,680 samples (1 ms) | 7,680 samples (0.500 ms) |
| Coarse CFO | ±7,500 Hz in 2,500 Hz steps | ±15,000 Hz in 5,000 Hz steps |

For Case C, `(512 + 44) + 13 × (512 + 36) = 7,680`. Slot symbol 7 has
a short prefix and the next long prefix is at symbol 14. The generator
starts both profiles' first block at slot symbol 2. All four symbols use
short prefixes.

| Shared parameter | Value |
| --- | --- |
| FFT size | 512 (`Fs / SCS`) |
| SSB span | 240 subcarriers x 4 OFDM symbols |
| PSS / SSS placement | 127 elements on SSB-local subcarriers `56..182`, PSS in symbol 0, SSS in symbol 2 |
| PSS-to-SSS useful-start offset | 1,096 samples (`512 + 36 + 512 + 36`) |
| Total SSS lookahead | 1,608 samples (`1,096 + 512`) |
| Cell ID space | 3 `N_ID_2` x 336 `N_ID_1` = 1,008 PCIs (`PCI = 3 * N_ID_1 + N_ID_2`) |

Scope excludes SIB decoding, LDPC channel coding, MIMO, beam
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
"$bin" generate "$work/noise" --kind noise --noise-rms 0.5 --seed 36
"$bin" generate "$work/faded" --kind ssb --samples 38400 --start 4096 \
  --cfo-hz -3750 --snr-db 10 --seed 81 --tap 5:1,0 --tap 8:0,0.2
"$bin" detect "$work/faded/capture.json" > "$work/faded.json"
"$bin" compare "$work/faded/truth.json" "$work/faded.json" --timing-tolerance 5
"$bin" detect "$work/quiet/capture.json"
```

The first example spells out the defaults for PSS alone. Both `pss_sss` and
`ssb` accept `--n-id-1` in 0..335 (default 42). The gain applies to the whole
burst. `--beta-pss` scales only PSS by 1 (default) or √2 (about +3 dB).
A pair leaves the intervening symbol empty. A complete block occupies 2,192
samples starting 36 samples before `--start`, including four short prefixes.

For an impulse, `--start` gives the sample index. A unit complex tone uses a
signed bin in units of SCS, defaulting to 1. Options follow the path arguments.
All five commands write JSON to stdout by default and accept `--format csv`.
Save JSON for `compare`.
Use `--help` for syntax and `--version` for the package and standards editions.

Exit code 0 means the command completed, including an empty result or a
comparison with misses. Code 2 indicates a command or option parsing error.
Code 1 indicates an input, generation or I/O error. Diagnostics go to stderr.

### Generate and decode a MIB

`generate --kind ssb` keeps the original fixture waveform unless you supply
`--sfn` (0..1023). A coded block accepts `--ssb-index` (0..3 at 15 kHz or
0..7 at 30 kHz), `--half-frame` (0 or 1) and `--k-ssb` (0..31). All three
default to zero. The CLI sets common spacing to the selected profile, permits
reselection and leaves the cell unbarred. The library exposes the other
wire fields in `pbch.Mib`.

```bash
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  zig build -Doptimize=safe
  bin=zig-out/bin/truffe
  "$bin" generate "$work/cell" --kind ssb --profile 30khz --sfn 642 \
    --ssb-index 5 --half-frame 1 --k-ssb 22 --cfo-hz 1250
  "$bin" detect "$work/cell/capture.json" --equalize
  "$bin" decode "$work/cell/capture.json" --equalize --l-max 8
  "$bin" decode "$work/cell/capture.json" --format csv
)
```

`decode` runs the same blind search as `detect`. Only `candidate_pci` peaks
with 2,156 samples available from the useful PSS start reach the decoder.
The default maximum number of SSBs per half-frame is four at 15 kHz and
eight at 30 kHz. Use `--l-max 4` or `--l-max 8` when the deployment differs.
`--equalize` affects SSS only. PBCH always uses its own reference signals.

JSON has a `candidates` array in peak order. CSV has one row per attempt.
`dmrs_score` belongs to the validated hypothesis, or the strongest if both
attempts fail. `dmrs_margin` is the strongest score minus the second score,
zero for a tie. A failed CRC or inconsistent payload gives `crc_ok=false`
with null MIB fields in JSON and empty fields in CSV. `compare` accepts
the separate schema 3 `detect` report.

### How PBCH recovers the MIB

[TS 38.212 section 7.1](https://www.etsi.org/deliver/etsi_ts/138200_138299/138212/17.11.00_60/ts_138212v171100p.pdf#page=110)
defines the broadcast coding chain. The encoder interleaves the 24 MIB
message bits and eight timing and placement bits, then scrambles 29 of
them. The half-frame bit and two SFN bits stay clear. CRC-24C protects
the scrambled payload. The input interleaver distributes 56 bits among
512 Polar positions. A sub-block permutation and repetition produce 864
bits. A second Gold sequence depends on PCI and SSB index. The resulting
432 QPSK symbols share the grid with 144 DM-RS pilots as specified by
[TS 38.211 sections 7.3.3 and 7.4.1.4](https://www.etsi.org/deliver/etsi_ts/138200_138299/138211/17.11.00_60/ts_138211v171100p.pdf).

1. Correct CFO and transform 512 samples at offsets 548, 1,096 and 1,644.
   Extract signed bins −120..119. For each of eight pilot sequences, remove
   the reference phase and sum adjacent channel products within symbols 1
   and 3. Divide the magnitude by total pilot energy. Adjacent pilots can
   agree even when the channel rotates across the whole band.
2. Try the strongest hypothesis, then the runner-up if validation fails.
   Interpolate complex channel estimates linearly in frequency, clamping
   the edges. Each full symbol and each side of the SSS gap in symbol 2
   gets its own estimate. This tolerates independent symbol phases.
3. Estimate noise from second differences of the symbol 1 and symbol 3
   pilots, averaging both positive estimates or falling back to the
   surviving estimate if one symbol is zeroed. Multiply each data bin by
   the conjugate channel and scale its real and imaginary parts by
   `2√2 / σ²`. Undo the channel scrambling by changing signs and add
   repeated log-likelihood ratios at their original Polar positions.
4. The CRC-aided successive cancellation list decoder keeps eight paths
   using min-sum metrics. Two fixed arrays hold parents and survivors.
   Check CRC-24C in metric order, reverse the payload scrambling and
   interleaving, and require both the MIB choice bit and the two reserved
   bits to be zero. For four SSBs, the DM-RS index must equal
   `ssb_index + 4 × half_frame`. For eight, the DM-RS index gives the SSB
   index directly.

### Synthetic channels and SNR

For `pss`, `pss_sss` and `ssb`, the generator builds the clean waveform
including gain, PSS boost and prefixes. It then applies these operations in order.

1. Up to 16 CLI taps use `--tap DELAY:RE,IM`. Delays are nonnegative whole
   samples. Divide every complex gain by `sqrt(sum |h|²)`, then sum delayed
   copies of the input. The causal filter walks backwards to preserve unread
   inputs. Samples outside the capture are zero and the tail is truncated.
   Tap power must be positive. Omitting taps leaves the channel flat.
2. `--cfo-hz f` multiplies sample `i` by `exp(+j 2π f i / Fs)` from the
   start of the capture. The default is zero.
3. `--snr-db S` adds circular complex white Gaussian noise to every sample.
   Omitting it leaves the burst noiseless. With nonzero gain `g` and PSS scale `β`,
   clean mean power over the 512 useful PSS samples is
   `P_pss = |g|² β² 127 / 512²` (zero gain is rejected when `--snr-db` is set).
   Define `S = 10 log10(P_pss / P_noise)`.
   Each I and Q component has standard deviation
   `sqrt(P_pss × 10^(−S/10) / 2)`. Neither padding nor fading changes the
   reference. PSS subcarrier Es/N0 in dB is `S + 10 log10(512/127)`, about
   `S + 6.0547`.

For `--kind noise`, `--noise-rms` sets the positive complex RMS (default 1).
Each component has standard deviation RMS/√2. Both noise modes accept
`--seed`, an unsigned 64-bit integer defaulting to zero. Zig's
`std.Random.DefaultPrng` supplies two `floatNorm(f64)` draws per sample.
The same options and seed replay the capture with the pinned toolchain.
All impairment values must be finite.

## File and report formats

Manifests and the `detect`, `inspect` and `compare` reports use
`schema_version = 3`. The separate [decode report](#generate-and-decode-a-mib)
contains only the candidate array. The CLI rejects unknown
fields and older schema versions. JSON inputs may be up to 65,536 bytes each.
The loader resolves the I/Q filename relative to the capture manifest, so
the working directory can be anywhere. It accepts a single regular filename and
rejects path separators, dot directories, symbolic links and non-regular files
such as named pipes.

```json
{
  "schema_version": 3,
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
`inspect`, `detect` and `decode` need only this manifest and its samples.
They decode up to 8,192 pairs per read using a 64 KiB byte buffer.
`inspect` accumulates energy and peak power in sample order and reuses a
128 KiB decoded buffer. `detect` and `decode` keep one contiguous complex
`f64` array (2,457,600 bytes for 20 ms of Case A or 4,915,200 for Case C).
The receiver's `PssTemplates`, `FftCorrelator` and `Workspace`
take 221,208, 688,192 and 229,440 bytes respectively on x86_64 Linux,
independent of capture length.

Only the evaluator reads `truth.json`. Its `expected` field holds one burst
or `null` for a negative capture.

```json
{"schema_version":3,"sample_count":8192,"expected":{"sample_index":4096,"n_id_2":1,"n_id_1":42,"pci":127,"cfo_hz":3750}}
```

For PSS alone, omit both `n_id_1` and `pci` or set both to `null`. A PCI
requires both values, the correct identity equation and at least 1,608 samples
remaining at the expected index. All bursts require a complete useful PSS.
Generated truth records the useful start before channel delay and the injected
CFO. The optional expected `cfo_hz` must be finite when supplied.

The schema 3 reports use the following fields. CSV uses the same names in the
order shown, with one header row. The capture CSV follows the field order
in the example above.

| Command | Fields after `schema_version` |
| --- | --- |
| `inspect` | `profile`, `sample_rate_hz`, `sample_count`, `energy` (sum of squared magnitudes), `peak_magnitude` |
| `detect` | `sample_count`, `candidates` (an array of the candidate objects below) |
| `compare` | `matches`, `misses`, `false_alarms`, `ambiguous`, `wrong_pci`, `timing_error_samples`, `cfo_error_hz` |

Each candidate contains `sample_index`, `coarse_cfo_hz`, `cfo_hz`, `n_id_2`, `score`, `competing_nid2`,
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
Schema 3 detection reports omit the capture profile. One common supported
profile grid must contain every candidate's coarse CFO and bound every
refinement. Each refined CFO must be finite and within one SCS of its
coarse value.

`compare` requires equal sample counts and evaluates candidates independently
of their order. It accepts at most one match. Timing is exact by default.
`--timing-tolerance N` permits up to N samples early or late, inclusive.
The closest matching identity wins, with ties going to the earlier index.
The `n_id_2` must match. PSS-only truth accepts `pss_only` or `incomplete_window`. PCI
truth requires `candidate_pci` with the exact `n_id_1` and `pci`. If timing and
PSS identity are correct but the expected PCI is missing, a single PSS-only
result at that offset gives a miss alone. A wrong or invented PCI counts as a
false alarm and leaves a miss unless another candidate matches. Other incorrect
or extra accepted results also count as false alarms. Both ambiguous statuses
increment `ambiguous` separately and cannot satisfy the expected burst.
The `wrong_pci` count is the subset of false alarms that report a different
PCI inside the timing tolerance when truth specifies a PCI. Both errors are
signed, detected minus expected. They are null on a miss or negative capture.
CFO error is also null when truth omits the offset.

## Transform and detection conventions

SSS extraction and waveform generation use a 512-point in-place radix-2 FFT. The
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
immediately before the useful start for either profile. For a useful
start of 4096 the prefix spans 4060 through 4095. The detector searches
every complete 512-sample window, including the last possible start.
Captures shorter than a symbol yield no candidates.

For a window `x` and reference `r`, the score is
`|sum(x * conj(r))|² / (sum(|x|²) * sum(|r|²))`. All 21 hypotheses share
one window energy. The direct oracle sums it in sample order. The FFT
search adds suffix and prefix sums from 512-sample chunks so a strong
burst leaving a window cannot erase a weak signal through subtraction.
Both skip non-finite results and windows below energy `1e-12`.

The blind search advances by 1,537 starts per 2,048-sample block. The
remaining 511 lags would wrap and are discarded. Each input FFT feeds
21 products with zero-padded reference spectra and 21 inverse FFTs.
The search directly checks windows near either gate, windows with less
than 0.01% of block energy and whole blocks with non-finite energy.
The study reports these as `fallback_windows`. Routine rescoring of the
selected peaks is separate. See the [FFT decision](decisions/0004-fft-correlation.md)
for the scaling, error tolerances and proof of the 7,162-entry retention bound.

Each of three PSS identities has seven pre-rotated conjugates. The grid
step is `SCS / 6`, or 1/3072 cycles per sample for both profiles. The
receiver shares the time-domain and FFT templates. At an offset, equal
scores favor the lower grid index, then the lower identity. The competing
score is the strongest *other identity across the whole grid*. A second
frequency for the same identity cannot disqualify a mid-grid signal.
The frozen PSS threshold is 0.15. Global selection takes
up to eight peaks in descending score order, breaking ties by earlier index
and then smaller identity. Selected starts must be at least 512 samples apart.
See [the peak selection decision](decisions/0001-global-peak-selection.md).

Each selected peak gets a fine CFO estimate. Correlate each half of the
useful PSS against the winning template to obtain `c0` and `c1`. Add
`arg(c1 × conj(c0)) × Fs / (2π × 256)` Hz to the coarse hypothesis.
Derotate by that estimate and repeat with the unrotated reference to reduce
bias from uneven energy in the halves. A zero or non-finite product or an
estimate outside the pull-in interval leaves the coarse value in place.

Only PSS peaks scoring at least twice their runner-up go on to SSS.
Starting 1,096 samples after each useful PSS start, the receiver multiplies
sample `k` of the 512-sample SSS window by `exp(−j 2π cfo_hz k / Fs)`.
It transforms the corrected window and collects the 127 sync bins
in order, 448..511 then 0..62. It sums energy only over these bins so PBCH
sidebands cannot pass the energy gate. The minimum is `5.12e-10`, equivalent
to `1e-12` in the time domain under the unscaled FFT.

For each of 336 possible `n_id_1` values at the selected `n_id_2`, the score
is `|sum(y[n] * d_sss[n])|² / (127 * sum(|y[n]|²))`. The squared magnitude
makes the result insensitive to a common phase rotation of SSS relative
to PSS. Each of three shifts of the first sign sequence serves 112 shifts
of the second. Equal scores favor the smaller identity. The frozen
minimum score is 0.15 and the winner must score at least twice the runner-up.
See [the SSS search decision](decisions/0002-sss-after-peak-selection.md)
and [the CFO and threshold decision](decisions/0003-cfo-search-and-calibrated-thresholds.md).

### Reading the correlation plots

The independent `pci127_ssb_cfo_pos3750_idx4096` capture puts the true
CFO halfway between two grid points. The top panel keeps the maximum
score in each of 512 columns. The middle panel holds the winning sample
and PSS identity fixed. Both nearby CFOs round to 0.9774. The detector
starts at +2,500 Hz and refines twice. The last panel shows all 336 SSS
scores after correction. The runner-up belongs to a different identity.

![PSS peak at 4096, CFO refinement to +3750 Hz and SSS identity 42 for PCI 127](plots/correlation.svg)

## Seeded 5 ms study

These measurements come from `mise run eval` with Zig 0.17.1 on x86_64
Linux, optimize mode `safe`. The runner passes 38,400 complex `f64` samples
directly from generator to detector. CLI tests cover conversion to and from
`cf32_le` separately. The runner reuses its template bank and scratch space.
All runs use the same frozen thresholds. The FFT run reproduced the
direct study tables below at the precision shown, including all multipath
rows. It used 30 fallback windows across 470 captures.

### Calibration and held-out noise

Calibration uses seeds `1000–1181` across three disjoint 5 ms sets before
evaluating the held-out sets (`2000–2029`, `2100–2288`, `3000–3006`).

Noise-only captures report the maximum normalized PSS score over 37,889
complete windows and 21 hypotheses per window, before the score threshold,
at unit complex RMS:

| Set | Inclusive seeds | Captures | Minimum | Median | Maximum | False alarms/capture |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Calibration noise | 1000–1019 | 20 | 0.022008 | 0.024917 | 0.030272 | 0.0000 |
| Held-out noise | 2000–2029 | 30 | 0.021648 | 0.025890 | 0.032209 | 0.0000 |

Calibration also measures SSS on pure noise (PSS-only bursts at +3 dB SNR,
where PSS triggers reliably and the SSS symbol contains only AWGN) and on
positive complete SSBs near the operating cliff (−6 and −4 dB, 3 trials per
CFO across all 7 CFOs):

| Calibration set | Inclusive seeds | SNR dB | Hits | Wrong / invented | PSS min / med | SSS min or med / max | SSS margin min or med / max |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PSS-only (noise in SSS) | 1100–1120 | 3 | 21/21 | 0 invented | - | med 0.0462 / max 0.0670 | med 1.16 / max 1.69 |
| Complete SSB | 1140–1160 | -6 | 21/21 | 0 wrong | 0.1554 / 0.2078 | min 0.4159 / med 0.5196 | min 6.89 / med 12.55 |
| Complete SSB | 1161–1181 | -4 | 21/21 | 0 wrong | 0.2533 / 0.2893 | min 0.5328 / med 0.6137 | min 11.64 / med 14.99 |

On calibration data, PSS noise peaked at 0.030272 while −6 dB SSBs dipped to
0.1554, and SSS noise peaked at 0.0670 (max margin 1.69) while −6 dB SSBs
stayed above 0.4159 (min margin 6.89). Freezing both score gates at 0.15 and
both margins at 2.0 leaves more than 2× headroom above both calibration noise
maxima (and 1.93× headroom above the worst-case clean pre-CP sidelobe of
0.07782 on `N_ID_2 = 2`, vs. 0.06123 on `0` and 0.06919 on `1`) while
recovering 21/21 −6 dB calibration captures with zero invented PCIs. Thirty
held-out noise captures give limited evidence about rare false alarms.
The 20 ms study checks the same gates on separate calibration captures.

### Held-out complete SSBs

Seeds 2100–2288 advance by trial, then CFO, then SNR in table order.
Each seed drives AWGN. A separate PRNG seeded with the trial seed plus
10,000 selects PCI, useful start (36–36,200) and phase. Gain magnitude is
0.5 and PSS scale is 1. Each row has three captures per CFO. The seven
hit counts run in order of **−7500, −3750, −1250, 0, +1250, +3750, +7500 Hz**.

A hit requires the correct PCI within ±2 samples. The timing column gives
mean and maximum absolute error in samples. The split-half column gives
RMSE and maximum absolute error in Hz. The CP column gives RMSE in Hz
using the phase between the 36-sample prefix and repeated tail, unwrapped
around the winning coarse CFO. Both estimators use the same detected start.
Error statistics include matches only. A dash means no observations.

| SNR dB | Hits (rate) | Hits by CFO | Misses | Wrong PCI | FA/capture | Ambiguous | Timing mean / max | Split RMSE / max | CP RMSE |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -10 | 0/21 (0.0%) | 0 0 0 0 0 0 0 | 21 | 0 | 0.0000 | 0 | - / - | - / - | - |
| -8 | 2/21 (9.5%) | 1 0 0 0 0 1 0 | 19 | 0 | 0.0000 | 0 | 0.000 / 0 | 265.61 / 301.49 | 2372.76 |
| -6 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 611.76 / 1759.04 | 2264.72 |
| -4 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 464.82 / 1034.04 | 978.18 |
| -2 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 383.11 / 786.42 | 522.79 |
| 0 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 316.47 / 696.82 | 472.22 |
| 3 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 239.81 / 609.84 | 357.59 |
| 6 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 142.98 / 291.00 | 174.66 |
| 10 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 99.16 / 246.79 | 129.92 |

All 149 matches had exact timing. At −8 dB only two captures matched, so
the low RMSE there says little about performance on the 19 misses. Each
tested SNR from −6 dB upward gave 21 matches in 21 trials.

### Multipath and unequalized SSS

The same seven CFOs use seeds 3000–3006, one per frequency. Reusing these
seeds across channels and noise levels pairs each trial with the same PCI,
offset and phase. The generator normalizes the gains below to unit summed
tap power. Delays count complex samples.

| Channel | Delays | Complex gains before normalization |
| --- | --- | --- |
| flat | 0 | 1 |
| mild | 0, 3 | 1, 0.4j |
| selective | 0, 6 | 1, 0.8 |
| equal | 0, 8 | 1, 1 |
| near-CP | 0, 12, 28 | 0.7, 0.5 exp(j1.2), 0.5 exp(−j0.8) |
| beyond-CP | 0, 44 | 0.75, 0.66j |
| dense6 | 0, 5, 11, 17, 23, 30 | all 1 |
| dense8 | 0, 4, 9, 14, 19, 24, 29, 35 | all 1 |

Each row covers seven captures. Clean means no added noise. Exact and
window counts require the right PCI at zero error or within the largest
tap delay in either direction, respectively. Wrong PCI uses the same window. The signed
timing range includes detected peaks within 48 samples of the original
start, so it also shows peaks just outside the matching window.

PSS is the median capture maximum before thresholding. SSS and margin are
medians of the reported SSS score and winner/runner-up ratio at those peaks.
Each populated SSS cell has seven observations. A dash means the blind
search found no peak. The last column isolates SSS by scoring the original
useful window with known CFO and PSS identity after blind detection. It
shows median score and correct identifications passing both gates. This
diagnostic cannot change the blind result.

| Channel | SNR dB | Timing range | PSS | SSS | Margin | Exact | Window | Wrong PCI | Known-sync SSS (hits) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| flat | clean | 0..0 | 0.978 | 1.000 | 55.81 | 7/7 | 7/7 | 0 | 1.000 (7/7) |
| flat | 10 | 0..0 | 0.890 | 0.975 | 40.74 | 7/7 | 7/7 | 0 | 0.976 (7/7) |
| flat | 0 | 0..0 | 0.482 | 0.800 | 20.89 | 7/7 | 7/7 | 0 | 0.800 (7/7) |
| mild | clean | 0..0 | 0.856 | 0.874 | 26.27 | 7/7 | 7/7 | 0 | 0.874 (7/7) |
| mild | 10 | 0..0 | 0.778 | 0.853 | 25.03 | 7/7 | 7/7 | 0 | 0.853 (7/7) |
| mild | 0 | 0..0 | 0.417 | 0.690 | 17.92 | 7/7 | 7/7 | 0 | 0.695 (7/7) |
| selective | clean | 0..0 | 0.520 | 0.530 | 9.96 | 7/7 | 7/7 | 0 | 0.530 (7/7) |
| selective | 10 | 0..0 | 0.458 | 0.515 | 9.59 | 7/7 | 7/7 | 0 | 0.515 (7/7) |
| selective | 0 | -1..0 | 0.219 | 0.385 | 7.83 | 6/7 | 7/7 | 0 | 0.404 (7/7) |
| equal | clean | -1..-1 | 0.492 | 0.500 | 11.62 | 0/7 | 7/7 | 0 | 0.496 (7/7) |
| equal | 10 | -1..9 | 0.454 | 0.491 | 10.67 | 0/7 | 4/7 | 0 | 0.480 (7/7) |
| equal | 0 | -1..9 | 0.262 | 0.408 | 8.82 | 0/7 | 3/7 | 0 | 0.395 (7/7) |
| near-CP | clean | 0..0 | 0.492 | 0.497 | 11.93 | 7/7 | 7/7 | 0 | 0.498 (7/7) |
| near-CP | 10 | 0..0 | 0.437 | 0.482 | 11.15 | 7/7 | 7/7 | 0 | 0.482 (7/7) |
| near-CP | 0 | 0..0 | 0.235 | 0.390 | 7.91 | 7/7 | 7/7 | 0 | 0.390 (7/7) |
| beyond-CP | clean | 0..0 | 0.558 | 0.564 | 14.42 | 7/7 | 7/7 | 0 | 0.564 (7/7) |
| beyond-CP | 10 | 0..0 | 0.504 | 0.547 | 14.24 | 7/7 | 7/7 | 0 | 0.547 (7/7) |
| beyond-CP | 0 | 0..0 | 0.278 | 0.437 | 10.06 | 7/7 | 7/7 | 0 | 0.440 (7/7) |
| dense6 | clean | 1..2 | 0.205 | 0.203 | 4.50 | 0/7 | 7/7 | 0 | 0.174 (7/7) |
| dense6 | 10 | 1..2 | 0.184 | 0.194 | 3.69 | 0/7 | 7/7 | 0 | 0.165 (7/7) |
| dense6 | 0 | - | 0.095 | - | - | 0/7 | 0/7 | 0 | 0.121 (1/7) |
| dense8 | clean | 1..1 | 0.215 | 0.213 | 5.39 | 0/7 | 7/7 | 0 | 0.166 (7/7) |
| dense8 | 10 | 1..2 | 0.195 | 0.202 | 4.68 | 0/7 | 7/7 | 0 | 0.158 (6/7) |
| dense8 | 0 | - | 0.106 | - | - | 0/7 | 0/7 | 0 | 0.118 (2/7) |

The equal paths split timing between the two arrivals. At +10 and 0 dB,
peaks ranged from one sample early to nine late. A peak at +9 falls outside
the ±8 window even if its PCI is right. The path delayed by 44 samples
extends past the 36-sample prefix, yet its stronger direct path still gave
exact recovery in all 21 trials.

The dense channels show two losses. At +10 dB both recovered 7/7 PCIs
within the tap window, with peaks one or two samples late. At 0 dB the
median maximum PSS scores fell to 0.095 and 0.106. No PSS peak passed, so
the blind detector never ran SSS. Even with known synchronization, the
median SSS scores fell below 0.15, giving only 1/7 and 2/7 correct
identifications. Frequency-selective fading changes amplitude and phase
across the 127 bins. A common phase correction cannot undo those changes.
These results describe the listed taps and seeds, with no universal limit
on the number of paths.

The figure uses the same seven seeds and estimator. Alongside the mild
channel it adds two cases for the plot only. The three equal taps arrive
at 0, 5 and 11 samples. The four equal taps arrive at 0, 12, 28 and 44.
The generator normalizes total tap power. At 0 dB the four-tap channel
gave 3/7 delay-window hits and 7/7 correct SSS identities with known
timing and CFO. The note below the bars refers to `dense6` and `dense8`
in the table.

![Exact, delay-window and known-sync hits for two, three and four taps. At 0 dB the six- and eight-tap channels never cleared the PSS gate.](plots/multipath.svg)

### PSS-assisted SSS equalization

Run `zig build eval -Doptimize=safe -- --equalize` to replay the paired
5 ms trials above. `ma3_mmse` removes the known PSS signs from the 127
CFO-corrected bins, then averages three adjacent channel estimates with
replicated edges. The noise estimate is the mean squared magnitude of the
125 raw second differences divided by six, floored at 10⁻¹² times the
smoothed mean channel power. Each corrected SSS bin becomes
`Y × conj(H) / (|H|² + σ²)`. This limits amplification in deep fades.
Both modes use the same normalized non-coherent scorer and acceptance gates.

Each cell gives baseline → equalized hits out of seven. Blind hits use the
delay window. Both modes gave zero wrong PCIs across all 168 trials.

| Channel | Blind clean | Blind +10 dB | Blind 0 dB | Known clean | Known +10 dB | Known 0 dB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| flat, mild, selective, near-CP, beyond-CP (each) | 7 → 7 | 7 → 7 | 7 → 7 | 7 → 7 | 7 → 7 | 7 → 7 |
| equal | 7 → 7 | 4 → 4 | 3 → 3 | 7 → 7 | 7 → 7 | 7 → 7 |
| dense6 | 7 → 7 | 7 → 7 | 0 → 0 | 7 → 7 | 7 → 7 | 1 → 7 |
| dense8 | 7 → 7 | 7 → 7 | 0 → 0 | 7 → 7 | 6 → 7 | 2 → 7 |

At 0 dB the dense channels still miss the PSS gate. The gains apply when
the SSS scorer receives the correct timing, PSS identity and CFO.
The flat-channel unit test recovered 49/49 identities from −6 to +10 dB
with a winner/runner-up ratio above three and accepted 0/30 noise windows.
With timing and CFO supplied, PBCH decoded 7/7 blocks at −4 dB on each
of flat, dense6 and dense8 (PCI 793, Case C, seeds 0..6).

## Seeded 20 ms study

`mise run eval:20ms` uses Zig 0.17.1 in `safe` mode on x86_64 Linux.
The study passes 153,600 complex `f64` samples to the detector, giving
153,089 complete windows per capture. The FFT search used zero fallback
windows across 402 captures. After `zig build eval -Doptimize=safe --`,
choose `--profile 5ms` (default), `--profile 20ms` or `--profile 30khz`.
The two 20 ms studies use separate seeds and omit the paired multipath study.

### Calibration and noise

| Set | Inclusive seeds | Captures | Minimum | Median | Maximum | False alarms/capture |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Calibration noise | 20000–20049 | 50 | 0.025206 | 0.028359 | 0.033771 | 0.0000 |
| Held-out noise | 21000–21099 | 100 | 0.024608 | 0.028687 | 0.039470 | 0.0000 |

| Calibration set | Inclusive seeds | SNR dB | Hits | Wrong / invented | PSS min / med | SSS min or med / max | SSS margin min or med / max |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PSS-only (noise in SSS) | 20100–20120 | 3 | 21/21 | 0 invented | - | med 0.0469 / max 0.0637 | med 1.12 / max 1.58 |
| Complete SSB | 20200–20220 | -6 | 21/21 | 0 wrong | 0.1599 / 0.1994 | min 0.4213 / med 0.5119 | min 7.28 / med 12.21 |
| Complete SSB | 20221–20241 | -4 | 21/21 | 0 wrong | 0.2228 / 0.2806 | min 0.5593 / med 0.6296 | min 10.20 / med 16.49 |

Keep both score gates at 0.15 and both margins at 2.0. The weakest
−6 dB calibration PSS scored 0.1599. The highest calibration noise PSS
scored 0.033771. SSS noise stayed below both gates. Zero false alarms in
100 held-out noise captures leaves uncertainty about rarer events.

### Held-out SSB sweep

Seeds 21100–21288 follow the same SNR, CFO and trial order as the 5 ms
study. Useful starts range from 36 to 151,400. The seven CFO columns
run in order of −7500, −3750, −1250, 0, +1250, +3750 and +7500 Hz.
The match tolerance is ±2 samples. Timing errors are in samples and
frequency errors in Hz, both over matches only.

| SNR dB | Hits (rate) | Hits by CFO | Misses | Wrong PCI | FA/capture | Ambiguous | Timing mean / max | Split RMSE / max | CP RMSE |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -10 | 0/21 (0.0%) | 0 0 0 0 0 0 0 | 21 | 0 | 0.0000 | 0 | - / - | - / - | - |
| -8 | 7/21 (33.3%) | 1 0 1 2 1 1 1 | 14 | 0 | 0.0000 | 0 | 0.000 / 0 | 633.93 / 1252.10 | 1281.12 |
| -6 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 505.66 / 990.60 | 2200.37 |
| -4 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 385.16 / 1059.68 | 1567.42 |
| -2 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 370.34 / 721.92 | 604.66 |
| 0 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 296.11 / 591.16 | 469.53 |
| 3 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 224.79 / 433.86 | 299.51 |
| 6 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 134.93 / 308.38 | 161.14 |
| 10 | 21/21 (100.0%) | 3 3 3 3 3 3 3 | 0 | 0 | 0.0000 | 0 | 0.000 / 0 | 83.45 / 140.84 | 139.02 |

All 154 matches had exact timing. Different seeds and burst positions
prevent attributing the higher −8 dB hit count to capture length alone.

![PCI recovery and CFO error for the two held-out sweeps. No frequency estimates enter the plot at −10 dB because neither search found a match.](plots/quality.svg)

## Case C recovery at 30 kHz

`zig build eval:30khz -Doptimize=safe` used 307,200 samples per 20 ms
capture, the same gates and a two-sample timing tolerance. Each SNR had
three trials at each of −15,000, −7,500, −2,500, 0, +2,500, +7,500 and
+15,000 Hz. Calibration used seeds 60000–60049 for noise, 60100–60120
for PSS alone and 60200–60241 for complete blocks. The 21 PSS-only
captures produced no invented PCIs.

The held-out sweep (61100–61288) recovered **151/189** PCIs with exact
timing, 38 misses, zero wrong PCIs, zero false alarms and no ambiguous
results. All 147 captures at −6 dB and above matched. There were no
fallback windows in the 402 searches.

| SNR (dB) | Matches | Split-half CFO RMSE (Hz) | Prefix CFO RMSE (Hz) |
| ---: | ---: | ---: | ---: |
| −10 | 0/21 | n/a | n/a |
| −8 | 4/21 | 1497.91 | 3281.30 |
| −6 | 21/21 | 1061.34 | 2884.50 |
| −4 | 21/21 | 818.69 | 2315.53 |
| −2 | 21/21 | 806.66 | 1225.38 |
| 0 | 21/21 | 554.80 | 1135.67 |
| 3 | 21/21 | 462.78 | 688.46 |
| 6 | 21/21 | 413.21 | 538.54 |
| 10 | 21/21 | 172.71 | 174.77 |

Held-out noise (61000–61099) gave **0 false alarms in 100 captures**.
The minimum, median and maximum of the strongest PSS scores were
0.025664, 0.030049 and 0.038043. This sample cannot exclude rare alarms.

## Release profiling

![Median wall and CPU time per 20 ms capture on preloaded buffers](plots/benchmark.svg)

The [release snapshot](plots/benchmark_snapshot.zon) records both timing
distributions as medians and interquartile ranges. `zig build plots`
reads those measurements without timing the local machine.

Truffe 1.0.0 ran with Zig 0.17.1, the native x86_64 Linux target on an Intel
Core Ultra 9 288V (Lunar Lake), four `f64` lanes and the process arena.
The build uses Zig's default linking and LTO settings. Reproduce with
`mise run bench:safe` (`-Doptimize=safe`) and `mise run bench`
(`-Doptimize=fast`). Scheduling and CPU frequency were uncontrolled.

Both captures use seed 41027 and 153,600 samples. One contains PCI 127
at sample 76800 with +3 dB SNR, +3750 Hz CFO and gain 0.5 + 0.25j.
The other contains unit-RMS noise. Each search reads the same decoded
`cf32_le` values from memory. Both FFT paths matched all direct candidate
fields and the maximum score within 1e-12, with zero fallback windows.

The direct search has one warmup and five timed trials. The other repeated
measurements have three warmups and 25 trials. Wall and process CPU
medians use `std.Io.Clock.awake` and `cpu_process`. IQR is the difference
between the 75th and 25th percentiles for each clock. Throughput and speedup
use median wall time. The offline ratio divides 20 ms of capture by search
time. It excludes file I/O and initialization and gives no real-time SDR
guarantee.

| Mode | Input | Search | Wall ms | CPU ms | Wall IQR ms | CPU IQR ms | MS/s | Offline | vs direct |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| safe | SSB | Direct | 1101.767310 | 1097.433573 | 0.693319 | 0.236163 | 0.1394 | 0.0182× | 1.00× |
| safe | SSB | Scalar FFT | 29.512876 | 29.396972 | 0.045676 | 0.038260 | 5.2045 | 0.6777× | 37.33× |
| safe | SSB | SIMD FFT | 13.471662 | 13.413342 | 0.036291 | 0.023530 | 11.4017 | 1.4846× | 81.78× |
| safe | Noise | Direct | 1100.975413 | 1097.231439 | 0.156532 | 0.088691 | 0.1395 | 0.0182× | 1.00× |
| safe | Noise | Scalar FFT | 29.371750 | 29.291008 | 0.029622 | 0.031048 | 5.2295 | 0.6809× | 37.48× |
| safe | Noise | SIMD FFT | 13.397490 | 13.357594 | 0.034655 | 0.024992 | 11.4648 | 1.4928× | 82.18× |
| fast | SSB | Direct | 1113.909809 | 1098.037843 | 0.426578 | 0.266861 | 0.1379 | 0.0180× | 1.00× |
| fast | SSB | Scalar FFT | 30.775914 | 30.316935 | 0.074063 | 0.049954 | 4.9909 | 0.6499× | 36.19× |
| fast | SSB | SIMD FFT | 14.422716 | 14.196315 | 0.065471 | 0.028416 | 10.6499 | 1.3867× | 77.23× |
| fast | Noise | Direct | 1113.580702 | 1097.986732 | 0.990235 | 0.301313 | 0.1379 | 0.0180× | 1.00× |
| fast | Noise | Scalar FFT | 30.667403 | 30.223355 | 0.085812 | 0.055380 | 5.0086 | 0.6522× | 36.31× |
| fast | Noise | SIMD FFT | 14.340128 | 14.142558 | 0.059838 | 0.011758 | 10.7112 | 1.3947× | 77.65× |

Each stage cell gives wall / CPU milliseconds per capture unless marked
per peak. The search processes 100 blocks. Stage timings come from a
separate instrumented run, so clock overhead and independent medians keep
them from summing to the full search time. Read timings use an open,
recently written file and include decoding. The fine CFO and SSS entries
are per peak, measured in batches of 1,000. Noise produced no candidates.

| Operation | safe SSB | safe noise | fast SSB | fast noise |
| --- | ---: | ---: | ---: | ---: |
| Cached read + decode | 0.399704 / 0.394328 | 0.171797 / 0.171059 | 0.447034 / 0.436494 | 0.164616 / 0.161463 |
| Unpack + block energy | 0.280082 / 0.278393 | 0.296166 / 0.289097 | 0.304242 / 0.299640 | 0.287336 / 0.282749 |
| Window energy | 0.313096 / 0.312158 | 0.314323 / 0.313512 | 0.298972 / 0.297994 | 0.299682 / 0.298866 |
| Forward FFTs | 0.413596 / 0.413431 | 0.415152 / 0.414496 | 0.415286 / 0.415898 | 0.419540 / 0.416694 |
| Products, inverse FFTs and max scan for all 21 hypotheses | 12.506789 / 12.466659 | 12.525368 / 12.490812 | 13.431101 / 13.239583 | 13.482391 / 13.312918 |
| Suppression and direct rescore | 0.010591 / 0.010614 | 0.000706 / 0.000732 | 0.013663 / 0.013021 | 0.000394 / 0.000442 |
| Two-pass fine CFO per peak | 0.004464 / 0.004444 | - | 0.004491 / 0.004432 | - |
| SSS extraction and 336 scores per peak | 0.068168 / 0.067936 | - | 0.068672 / 0.067743 | - |

One cold template and spectrum initialization took 0.654489 / 0.651881 ms
in `safe` and 1.060014 / 1.048564 ms in `fast`. Pre-rotation leaves 0 ms
of coarse CFO mixing during search. Linux peak RSS for the whole profiler
was 11,248 KiB in `safe` and 7,964 KiB in `fast`. The process also keeps
the direct scratch array, both FFT banks and the encoded capture.

### Case C timing at 30 kHz

`zig build bench -Doptimize=safe -- --profile 30khz` used Zig 0.17.1
on an Intel Core Ultra 9 288V (native x86_64 Linux, four lanes), with
the same allocator, build defaults and trial counts as above. Each
307,200-sample buffer spans 20 ms. Seed 41027 gave one noise capture
and one PCI 127 block at index 153600, +3 dB SNR and +7,500 Hz CFO.
The table reports medians and wall-time interquartile ranges in ms.

| Input | Search | Wall | CPU | Wall IQR | MS/s |
| --- | --- | ---: | ---: | ---: | ---: |
| SSB | Direct | 2205.233727 | 2197.462335 | 0.046283 | 0.1393 |
| SSB | Scalar FFT | 61.622733 | 61.382514 | 0.055997 | 4.9852 |
| SSB | SIMD FFT | 29.372438 | 29.243722 | 0.043771 | 10.4588 |
| Noise | Direct | 2206.172432 | 2197.625541 | 1.017956 | 0.1392 |
| Noise | Scalar FFT | 61.487978 | 61.254923 | 0.065926 | 4.9961 |
| Noise | SIMD FFT | 29.195585 | 29.071867 | 0.065410 | 10.5221 |

Both FFT paths matched the direct oracle with zero fallback windows.
SIMD processed 0.6809× real time for the SSB and 0.6850× for noise.
Peak RSS was 21,464 KiB for the whole benchmark.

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
`zig build fixtures:check` verifies the SHA-256 digest of each of the 40
files as well as comparing regenerated bytes. The table covers the sign
vectors and all thirteen sets of capture metadata, sample bytes and truth.

The nine full blocks follow [TS 38.211 sections 5.2.1, 7.3.3, 7.4.1.4 and 7.4.3](https://www.etsi.org/deliver/etsi_ts/138200_138299/138211/17.11.00_60/ts_138211v171100p.pdf).
They use SSB index zero and half-frame zero. Symbols 1 and 3 use all 240
subcarriers. Symbol 2 carries PBCH on 0..47 and 192..239 alongside SSS.
The DM-RS comb occupies 144 resource elements at `k = 4m + (PCI mod 4)`.
The remaining 432 carry QPSK symbols from an all-zero coded bit stream
scrambled with the PCI-seeded Gold sequence. These blocks exercise the full
resource grid without encoding an explicit MIB; an all-zero coded stream
can still coincide with a valid MIB (for example, PCI 0 decodes to SFN 560
and re-encodes identically).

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
| `pci127_ssb_cfo_pos3750_idx4096` | `candidate_pci` | 0.5 + 0.25j | 1 | 8192 |
| `pci502_ssb_cfo_neg7500_idx400` | `candidate_pci` | 0.6 - 0.3j | √2 | 3072 |

The three Case C captures below use 15,360,000 Hz. Every nonzero offset
rotates the direct carrier sums including each prefix at its own sample
position. PCI 793 exercises a half-step CFO and PCI 502 the negative edge.

| Directory | PCI | Gain | PSS scale | Samples |
| --- | ---: | --- | --- | ---: |
| `pci127_30khz_ssb_idx4096` | 127 | 0.5 + 0.25j | 1 | 8192 |
| `pci793_30khz_ssb_cfo_pos7500_idx4096` | 793 | 0.5 + 0.25j | 1 | 8192 |
| `pci502_30khz_ssb_cfo_neg15000_idx400` | 502 | 0.6 - 0.3j | √2 | 4096 |

`zig build test` verifies every fixture byte, runs a noiseless detector sweep
over all 1,008 PCIs and drives the CLI in temporary directories. The CLI
tests compare generated samples including prefixes against the independent
recordings within `1e-9` per component. They also cover missing and ambiguous
evidence, negative signals, malformed files and report formats.

## Receive-only SDR capture

`capture` reads one stream of interleaved I/Q pairs into a new directory.
The receiver runs offline on the completed capture. No physical SDR was
attached to the development Linux host. The tests exercise an OS pipe and
seeded ADC streams through quantization, DC removal, mixing, decimation
and MIB decoding. The hardware commands below are untested examples.

```sh
zig build -Doptimize=safe
zig build capture -Doptimize=safe -- rx --simulate --format cs8 \
  --rate-hz 15360000 --shift-hz -1920000 --pci 127 --sfn 642 \
  --dc-re 0.25 --dc-remove
./zig-out/bin/truffe inspect rx/capture.json
./zig-out/bin/truffe detect rx/capture.json
./zig-out/bin/truffe decode rx/capture.json
```

The example produces 192,000 samples at 7.68 MS/s. Look for PCI 127,
SFN 642 and `crc_ok: true`. The simulator places one useful PSS at output
index 4096 and samples the four OFDM symbols at the requested input rate.
It adds the specified shift and residual `--cfo-hz`, complex Gaussian
noise and `--dc-re` / `--dc-im` before rounding and saturating each ADC
component. `--snr-db` defaults to 30 dB relative to useful PSS power
before filtering. Defaults are PCI 127, seed 7001, zero CFO and DC,
`cs8` and the selected profile rate. Omit `--sfn` to fill PBCH data REs
with zero bits (for PCI 0, all-zero coded bits still coincide with a
CRC-valid Polar codeword as noted in the fixture table). Repeat the same
options and seed to replay the same bytes.

### Input and output contract

Choose exactly one of `--stdin` and `--simulate`. For stdin specify both
`--format` and `--rate-hz`. Each pair is I then Q. Keep tool diagnostics
off the binary stream.

| Format | Conversion per component | Sources |
| --- | --- | --- |
| `cu8` | Unsigned offset binary, (byte − 127.5) / 127.5 | Both |
| `cs8` | Signed byte / 128 | Both |
| `ci16_le` | Signed little-endian integer / 32768 | Both |
| `ci32_le` | Signed little-endian integer / 2147483648 | Stdin |
| `cf32_le` | Finite little-endian IEEE-754 float | Stdin |

`--duration-ms` defaults to 25 and sets a sample budget using the input
rate. Alternatively, `--max-samples` counts complex input pairs. A pipe
may end early on a complete pair. Empty input, partial pairs, NaN and
infinity fail the capture. The requested output must fit 2,097,152 pairs
(16 MiB), even if the pipe might close earlier. The tool refuses existing
output paths, including symlinks, and removes partial files on failure.

`--dc-remove` subtracts each 64 KiB input block's complex mean before
mixing, including the final short block. This removes constant receiver
leakage before the mixer shifts it. It also removes any signal mean in
that block, which matters for short input. The [conversion contract](#conversion-contract)
defines the shift sign, centered filter and decimation. Choose a shift
that keeps the complete SSB within the recorded bandwidth.

`capture.json` (schema 3) points to `samples.cf32`. The JSON summary on
stdout also goes to `rx_meta.json`. It records the source, format, rates
and counts, shift, decimation, DC removal and mean input I/Q before
correction. `clipped_samples` counts a pair once if either component hits
an integer rail or reaches magnitude 1 or more for floats. Optional
`--driver` and `--center-freq-hz` record provenance only. The external
program controls tuning, gain and sampling.

### Choosing a receiver

A 15 kHz SSB spans 240 × 15 kHz = 3.6 MHz. An 8-bit
[RTL-SDR](https://www.rtl-sdr.com/about-rtl-sdr/) tops out at 3.2 MS/s,
too narrow even before guard bands. Truffe requires an integer multiple
of 7.68 MS/s for `--profile 15khz` (default) or 15.36 MS/s for
`--profile 30khz`. The decimation factor must be 1 through 16.

| Input MS/s | 15 kHz factor | 30 kHz factor |
| ---: | ---: | ---: |
| 7.68 | 1 | Unsupported |
| 15.36 | 2 | 1 |
| 23.04 | 3 | Unsupported |
| 30.72 | 4 | 2 |
| 122.88 | 16 | 8 |

HackRF One at 15.36 MS/s supplies signed 8-bit pairs for either profile.
For bladeRF or USRP, check the actual rate, bandwidth and sample format
reported by the driver. Model and host throughput limit the available
rates. A 16-bit stream from an [Airspy R2](https://airspy.com/airspy-r2/)
at 10 MS/s needs external resampling for the 15 kHz profile.

These Linux examples assume one channel, a little-endian host and an
SSB centered at the chosen frequency. Set `freq` to the receive frequency
in Hz. The [HackRF utility](https://manpages.debian.org/unstable/hackrf/hackrf_transfer.1.en.html)
and [rx_sdr](https://github.com/rxseger/rx_tools) can write raw pairs to
stdout. For [uhd_rx_cfile](https://manpages.debian.org/bookworm/gnuradio/uhd_rx_cfile.1.en.html),
use a fresh file to keep any status messages separate.

```sh
freq=950000000
hackrf_transfer -r - -f "$freq" -s 15360000 -n 384000 |
  zig build capture -Doptimize=safe -- hackrf-rx --stdin --format cs8 \
    --rate-hz 15360000 --center-freq-hz "$freq" --driver hackrf

rx_sdr -f "$freq" -s 15360000 -n 384000 -F CS16 - |
  zig build capture -Doptimize=safe -- soapy-rx --stdin --format ci16_le \
    --rate-hz 15360000 --center-freq-hz "$freq" --driver SoapySDR

raw=$(mktemp)
uhd_rx_cfile -f "$freq" --samp-rate 30720000 -N 768000 -s "$raw" &&
  zig build capture -Doptimize=safe -- usrp-rx --stdin --format ci16_le \
    --rate-hz 30720000 --profile 30khz --center-freq-hz "$freq" --driver UHD < "$raw"
rm -f "$raw"
```

Check the producer's overrun messages and compare the reported input
count with the requested length. A raw pipe carries no timestamps or
indication of lost samples.

## Real SDR recordings

The two outdoor n78 recordings from Murcia each yielded a pair of strong
Case C candidates 20 ms apart. At 15 kHz, the detector found PCI 1007
twice in Golden Sniffer's 50 ms recording and PCI 1 on 14 occasions in
Benjamin Menkuec's recording. Those two sources leave the propagation
path unconfirmed.

### Conversion contract

`zig build convert -Doptimize=safe -- INPUT OUTPUT_DIR --format FORMAT --rate-hz HZ`
creates a new directory containing `samples.cf32` and `capture.json` and prints
the manifest to stdout. There is no `truth.json`. The converter accepts regular
files only and rejects symbolic links, partial pairs and non-finite samples.
Each little-endian pair is I followed by Q. It scales signed `ci16_le` by
2⁻¹⁵ and `ci32_le` by 2⁻³¹, and reads `cf32_le` at its original scale.

- `--start-sample` (default 0) and `--max-samples` (default the remainder)
  select a nonempty interval in complex **source** samples. A requested
  length beyond EOF or output over 2,097,152 samples is an error.
- `--sigmf-meta PATH` checks `global.core:datatype`, `global.core:sample_rate`,
  and single-channel `global.core:num_channels` (defaulting to 1 when omitted)
  against the flags in up to 64 KiB of JSON. Annotations never enter the
  detector. The converter uses the data file size for length.
- `--shift-hz` is the SSB reference frequency minus the recording center.
  For slice-relative index `n`, multiply by `exp(−j 2π shift_hz n / rate_hz)`.
  The oscillator restarts at the computed phase every 64 KiB of input.
  Zero shift skips mixing.
- The input rate must be `D × Fs` for integer `D` in 1..16. The default
  target is 7,680,000 Hz. Use `--profile 30khz` for 15,360,000 Hz. At D = 1
  the converter skips filtering. Otherwise it applies a centered
  Blackman-windowed sinc with `22 × D + 1` taps and keeps every Dth sample.
  The cutoff is 2.82 MHz for Case A or 5.64 MHz for Case C, midway between
  the SSB edge and output Nyquist. Output length is
  `ceil(length / D)`. Output index `k` corresponds to `start + k × D`.
  See the [preprocessing decision](decisions/0005-real-capture-preprocessing.md)
  for filter design and boundary handling.

### Outdoor n78 recordings in Murcia

Daniel Estévez, Luis Bernal-Escobedo and the Gaia laboratory, ANTS
research group at Universidad de Murcia published the
[Orange](https://doi.org/10.5281/zenodo.15966485) and
[Vodafone](https://doi.org/10.5281/zenodo.15966589) recordings under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). They used
a USRP N310 with outdoor Panorama LPB-7-27-NJ antennas. The operator
names come from the recording metadata. A PCI alone cannot identify
the network.

We took the first 25 ms of channel 0 from each file. Bytes 0–12,287,999
contain 3,072,000 complex `ci16_le` samples at 122.88 MS/s. After mixing
to the declared SS reference and decimating by eight with a 177-tap
filter, `inspect` reported 384,000 samples at 15.36 MS/s for each file.

| Recording | Center (MHz) | GSCN | SS reference (MHz) | Shift (Hz) | Energy | Peak magnitude |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Orange | 3650 | 7923 | 3610.56 | −39440000 | 10.913991638965733 | 0.06630647749916732 |
| Vodafone | 3750 | 8003 | 3725.76 | −24240000 | 0.4280272326312245 | 0.01657714045352092 |

The two highest PSS scores in each recording belong to the same PCI,
exactly **307,200 samples (20.000 ms)** apart. Orange gave PCI 793
at 31249 and 338449. Vodafone gave PCI 690 at 1967 and 309167.
Orange also repeated PCI 793 at 23569 and 330769 and PCI 794 at 20280
and 327480 with the same interval.

These are all eight retained candidates per capture, sorted by zero-based
useful PSS start. All had status `candidate_pci` and coarse CFO 0 Hz.
The reported CFO is the refined estimate. The eight-peak limit can omit
other occasions. A single peak does not establish a repetition period.

| Recording | PCI | Start | CFO (Hz) | PSS score | SSS score |
| --- | ---: | ---: | ---: | ---: | ---: |
| Orange | 794 | 20280 | -369.3374840727892 | 0.46351205699054154 | 0.37024886274366914 |
| Orange | 793 | 23569 | 660.7562726063081 | 0.49758139957403724 | 0.4252310589008542 |
| Orange | 793 | 31249 | 307.5066164760743 | 0.8975358311553313 | 0.915880035020898 |
| Orange | 794 | 327480 | -300.09861838596123 | 0.472772421941106 | 0.36929599920383055 |
| Orange | 793 | 330769 | 1046.3055016611982 | 0.4813557264338926 | 0.3897931952751078 |
| Orange | 793 | 335161 | 376.0282315171225 | 0.4683861987489511 | 0.5050082013730541 |
| Orange | 793 | 338449 | 190.46556369217518 | 0.9235426133110778 | 0.9117509398361168 |
| Orange | 793 | 342840 | 607.5492270483799 | 0.566738620500301 | 0.4799055910256411 |
| Vodafone | 690 | 1967 | -70.29030770440538 | 0.7876989851109839 | 0.7121793026531803 |
| Vodafone | 690 | 286133 | 121.01074069481487 | 0.20841859045455366 | 0.20241748334090826 |
| Vodafone | 690 | 289418 | 1327.1208337533042 | 0.4200991909478505 | 0.4090429260259396 |
| Vodafone | 716 | 294145 | 1.6326633362896394 | 0.15542425042120656 | 0.252877824804287 |
| Vodafone | 691 | 297101 | -573.6533172257691 | 0.2899467110384019 | 0.21024954368170906 |
| Vodafone | 690 | 301488 | -131.11981989849622 | 0.5583469915802429 | 0.6092670884086564 |
| Vodafone | 546 | 305059 | 2431.36712000253 | 0.20031268925976656 | 0.2815544510191865 |
| Vodafone | 690 | 309167 | 490.64032891682103 | 0.7314838338190839 | 0.713052807875217 |

Run this Bash block from the repository root. It verifies the hashes
before conversion and deletes both slices and the converted files on exit.

```bash
(
  set -euo pipefail
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  zig build -Doptimize=safe

  receive_n78() {
    local operator=$1 record=$2 shift_hz=$3 digest=$4
    local file="n78_${operator}_2025-07-15_ch0.sigmf-data"
    local raw="$work/$file" out="$work/$operator"
    curl -fsSL --range 0-12287999 --max-filesize 12288000 \
      "https://zenodo.org/api/records/$record/files/$file/content" -o "$raw"
    printf '%s  %s\n' "$digest" "$raw" | sha256sum -c -
    zig build convert -Doptimize=safe -- "$raw" "$out" \
      --profile 30khz --format ci16_le --rate-hz 122880000 --shift-hz "$shift_hz"
    zig-out/bin/truffe inspect "$out/capture.json"
    zig-out/bin/truffe detect "$out/capture.json"
    zig-out/bin/truffe decode "$out/capture.json" --l-max 8 --format csv
  }

  receive_n78 Orange 15966485 -39440000 \
    e7130c00cee9f706e9d179465b40550759cbd76c210bdde5ba7f0fee4e64d5d4
  receive_n78 Vodafone 15966589 -24240000 \
    ce88ed5de3afd1ee131203a445d4f13dc5b903b2a25ef6a64e9c4f6db3bb3857
)
```

### Golden Sniffer

The [sample file](https://github.com/5G-GoldenSniffer/5G-GoldenSniffer/blob/main/captures/iq_basic.sc16)
has 4,608,000 bytes or 1,152,000 complex `ci16_le` samples.
[example_basic.m](https://github.com/5G-GoldenSniffer/5G-GoldenSniffer/blob/main/examples/example_basic.m)
sets a 1,980 MHz center, 20 MHz bandwidth, 23.04 MS/s and CSI-RS IDs of 1007.
The [project](https://github.com/5G-GoldenSniffer/5G-GoldenSniffer) lists
USRP B210, N310 and X310 receivers and describes 1,980 MHz FDD experiments.
The [paper](https://github.com/5G-GoldenSniffer/5G-GoldenSniffer/blob/main/docs/assets/golden-sniffer.pdf)
reports an X310 for IQ acquisition. The example gives no file-specific
receiver model or NR band number. The center falls in the overlapping
n2 and n25 downlink ranges in [TS 38.104, Table 5.2-1](https://www.etsi.org/deliver/etsi_TS/138100_138199/138104/18.05.00_60/ts_138104v180500p.pdf#page=37).
The repository carries an [MIT license](https://github.com/5G-GoldenSniffer/5G-GoldenSniffer/blob/main/LICENSE).

We selected a 1,972.950 MHz SSB reference (−7,050,000 Hz shift) and
decimated by three. The 67-tap filter has a 2.82 MHz cutoff, unity DC
gain and 33 source samples of lookahead. `inspect` reported 384,000 samples,
energy 25.29374516465076 and peak magnitude 0.09320135955685448.

Both rows have status `candidate_pci`, PCI 1007, `N_ID_2 = 2`,
`N_ID_1 = 335` and coarse CFO +2,500 Hz. In both tables, starts are
zero-based useful PSS indices in time order. CFO and scores retain the
CSV precision. Margins divide each score by its runner-up and round to
two decimal places.

| Start | Source start | CFO Hz | PSS | PSS second | PSS × | SSS | SSS second | SSS × |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 79113 | 237339 | 1634.9861232134776 | 0.630464154776476 | 0.00035126716182133346 | 1794.83 | 0.9852269285045636 | 0.023234069115046985 | 42.40 |
| 232713 | 698139 | 1635.6732719144693 | 0.9542673077548164 | 0.0010658581242053 | 895.30 | 0.9700931548282092 | 0.02244893764715531 | 43.21 |

The starts differ by 153,600 samples (20 ms). Refined CFOs differ by
less than 0.7 Hz despite the change in PSS score. The detector received
neither the CSI-RS IDs nor a predicted burst time.

### MIBs from the three recordings

The [Murcia download and conversion commands](#outdoor-n78-recordings-in-murcia)
and the [Golden Sniffer reproduction script](#reproduce-the-measurements)
include the exact `decode` invocations. These results use the default
SSS scorer, no truth file and Zig 0.17.1 in `safe` mode. All six rows
passed CRC-24C and the MIB consistency checks. Each pair is 20 ms apart,
so the system frame number advances by two.

| Recording | PCI | Useful start | CFO Hz | DM-RS score | SSB index | Half | SFN | k_SSB | Common SCS bit | Type A bit | PDCCH config SIB1 | Barred bit | Reselection bit |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Golden Sniffer | 1007 | 79113 | 1634.986 | 0.979967 | 0 | 0 | 642 | 10 | 0 | 0 | 16 | 1 | 0 |
| Golden Sniffer | 1007 | 232713 | 1635.673 | 0.978470 | 0 | 0 | 644 | 10 | 0 | 0 | 16 | 1 | 0 |
| Orange | 793 | 31249 | 307.507 | 0.933419 | 5 | 0 | 750 | 22 | 1 | 1 | 164 | 1 | 0 |
| Orange | 793 | 338449 | 190.466 | 0.928061 | 5 | 0 | 752 | 22 | 1 | 1 | 164 | 1 | 0 |
| Vodafone | 690 | 1967 | −70.290 | 0.802057 | 6 | 0 | 584 | 6 | 1 | 1 | 164 | 0 | 0 |
| Vodafone | 690 | 309167 | 490.640 | 0.789786 | 6 | 0 | 586 | 6 | 1 | 1 | 164 | 0 | 0 |

The table preserves wire values. In FR1 the common spacing bit selects
15 or 30 kHz and the Type A bit selects position 2 or 3. A barred bit of
zero means barred. Reselection zero means allowed. These fields describe
the recorded broadcasts at capture time.

Across all peaks Golden Sniffer passed 2/2, Orange 7/8 and Vodafone 7/8.
Orange PCI 793 at 330769 and Vodafone PCI 691 at 297101 failed validation.
With `--equalize`, all six target rows still passed. Vodafone PCI 716 at
294145 fell below the SSS gate, leaving six valid MIBs in seven attempts
on that recording. This is one reason to keep the equalizer optional.

The first Golden Sniffer block also supplies an encoder check. Packing
the signs of the equalized channel symbols, real then imaginary and most
significant bit first, gives 108 bytes. All 864 bits matched the encoder.
The unit test stores only their SHA-256 digest.

### Menkuec / Estévez

Benjamin Menkuec (catkira) recorded a 5 MHz srsRAN Project gNB.
[Daniel Estévez's analysis](https://destevez.net/2023/08/demodulation-of-the-5g-nr-downlink/)
leaves open a cabled setup. The [trimmed data and metadata](https://github.com/daniestevez/jupyter_notebooks/tree/master/5G/catkira)
identify a PlutoSDR with SDRangel, one `ci32_le` channel centered at
1,876.954 MHz (band n3 downlink), recorded 2023-07-20. We used the
metadata rate of 7.68 MS/s, consistent with the filename and frame
spacing. The article says 7.86 MS/s. The [repository license notes](https://github.com/daniestevez/jupyter_notebooks#license)
give CC BY 4.0 for data where possible and reserve third-party rights.
The metadata gives no separate license for this file.

The 8,802,176-byte file contains 1,100,272 samples (143.26 ms).
`core:length` still says 4,210,688. The data SHA-512 below matches
`global.core:sha512`. We applied no frequency shift or decimation.
`inspect` reported energy 0.049497441465064185 and peak magnitude
0.003744424622401866.

The full search retained eight candidates, all PCI 1. To count repetitions
beyond that cap we searched consecutive 153,600-sample slices. Each complete
slice yielded two candidates. The last 25,072 samples yielded none.
All 14 rows have status `candidate_pci`, PCI 1, `N_ID_2 = 1`,
`N_ID_1 = 0` and coarse CFO 0 Hz. Full rank gives the order in the full
report. A dash marks an occasion found only in the slice reports.

| Slice start | Local start | Absolute start | Full rank | CFO Hz | PSS | PSS × | SSS | SSS × |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 70437 | 70437 | 1 | 23.01782398446877 | 0.9964847881103376 | 4264.70 | 0.9966870729036762 | 51.32 |
| 0 | 147237 | 147237 | 8 | -0.8321532554714355 | 0.9925993636075365 | 4532.38 | 0.9933554528378948 | 51.11 |
| 153600 | 70437 | 224037 | – | -13.860792483683413 | 0.9656416776333148 | 2002.83 | 0.9661864615706066 | 47.33 |
| 153600 | 147236 | 300836 | – | 11.591145844853688 | 0.972367576463861 | 1678.96 | 0.9732104249388823 | 48.98 |
| 307200 | 70436 | 377636 | 3 | 6.911359073361208 | 0.9958945977944507 | 3127.99 | 0.9960643990232468 | 51.78 |
| 307200 | 147236 | 454436 | 6 | -7.181557596604653 | 0.9944812828677915 | 4381.52 | 0.9945862585401677 | 50.61 |
| 460800 | 70436 | 531236 | – | 25.993328114592984 | 0.9687928230050653 | 2030.63 | 0.9682589405560154 | 48.90 |
| 460800 | 147235 | 608035 | – | 29.117680175877975 | 0.9706604766109572 | 1998.58 | 0.9708515814330884 | 50.10 |
| 614400 | 70435 | 684835 | 5 | -20.889795210738303 | 0.9952083115592858 | 3870.99 | 0.9954660012387243 | 50.25 |
| 614400 | 147235 | 761635 | 4 | 30.352296273448804 | 0.9955872838379396 | 4653.99 | 0.9954929855989945 | 51.10 |
| 768000 | 70435 | 838435 | – | -10.412088709743195 | 0.9715504579383996 | 2774.83 | 0.9709543573503128 | 50.21 |
| 768000 | 147234 | 915234 | – | 5.4905665247034605 | 0.9675885784779166 | 2061.34 | 0.9677278826931894 | 49.12 |
| 921600 | 70434 | 992034 | 7 | 30.299503979540805 | 0.994289048463396 | 3900.13 | 0.9943468129752812 | 51.16 |
| 921600 | 147234 | 1068834 | 2 | 2.6471769689145415 | 0.9959252366020551 | 4434.94 | 0.9965332944206213 | 50.99 |

Every absolute start equals the corresponding SigMF PSS annotation start
plus 36 samples of prefix. Thirteen nominal 10 ms intervals span 998,400
samples. The measured span is 1,068,834 − 70,437 = 998,397, a drift of
−3 samples over 130 ms. This is consistent with relative clock error,
though integer peak positions alone cannot establish its cause.
Both 10 ms and 20 ms are allowed by the
[`ssb-PeriodicityServingCell` field in TS 38.331](https://www.etsi.org/deliver/etsi_ts/138300_138399/138331/18.06.00_60/ts_138331v180600p.pdf#page=1103).
Truffe infers the spacing from detections. The MIB does not carry this periodicity.

### Reproduce the measurements

Run this Bash block from the repository root with Zig 0.17.1, curl and
GNU coreutils. The measurements used x86_64 Linux in `safe` mode.
The checksums pin the exact upstream bytes. The subshell removes the
downloads and converted files on exit.

```bash
(
set -eu
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
raw=https://raw.githubusercontent.com
gold=$raw/5G-GoldenSniffer/5G-GoldenSniffer/main/captures
catkira=$raw/daniestevez/jupyter_notebooks/master/5G/catkira
base=1876954_7680KSPS_srsRAN_Project_gnb_short
curl -fsSL "$gold/iq_basic.sc16" -o "$work/iq_basic.sc16"
for ext in sigmf-data sigmf-meta; do
  curl -fsSL "$catkira/$base.$ext" -o "$work/$base.$ext"
done
(
  cd "$work"
  sha256sum -c <<EOF
dcb59857439c4f67421180d699fbb7c68278ad6eb6a16d51c33304a417672fb1  iq_basic.sc16
3160dc7e5836dac6fffc80e5e08794f0a0d0c4b037b8fe09eee8b88ee492c556  $base.sigmf-data
6be9bbfe338a1ed01179fb6ac4b908d77da267ed5bee8f15ad529c1dad119e87  $base.sigmf-meta
EOF
  sha512sum -c <<EOF
1f8723a624543f83c4ca7807b46385348f6a66235d53c10233565915c63369caffffdad3f425808ac01a52f38263237cbe9b1570b83c1ec9fbe976a32173ed28  iq_basic.sc16
0bcd162b7fbcdd14b97088518cc682a26777e71a943cd7363dc917ab33b2900a91dc16ca04b0a8247468136aee28db475f1d03333bf36f47296b2264d565d869  $base.sigmf-data
709f3b90775c51ff454717b5b6526a9399a4f6b0a7cf9192a7e1656b68f56a688f1226cb9801a5b108ce4ca0da62a16fb088254b3a4cadfc85fb0c05eca1f4f7  $base.sigmf-meta
EOF
)
zig build -Doptimize=safe
measure_capture() {
  echo "$1"
  zig-out/bin/truffe inspect "$work/$1/capture.json" > "$work/$1.inspect"
  zig-out/bin/truffe detect "$work/$1/capture.json" --format csv > "$work/$1.csv"
  cat "$work/$1.inspect" "$work/$1.csv"
}
convert_sigmf() {
  name=$1
  shift
  zig build convert -Doptimize=safe -- "$work/$base.sigmf-data" "$work/$name" \
    --format ci32_le --rate-hz 7680000 --sigmf-meta "$work/$base.sigmf-meta" "$@" > /dev/null
  measure_capture "$name"
}
zig build convert -Doptimize=safe -- "$work/iq_basic.sc16" "$work/golden" \
  --format ci16_le --rate-hz 23040000 --shift-hz -7050000 > /dev/null
measure_capture golden
zig-out/bin/truffe decode "$work/golden/capture.json" --format csv
convert_sigmf full
for ((start=0; start<1100272; start+=153600)); do
  count=$((1100272 - start))
  if ((count > 153600)); then count=153600; fi
  convert_sigmf "$start" --start-sample "$start" --max-samples "$count"
done
)
```

### Synthetic checks for receiver limits

The [offline tests](../tests/real_world_test.zig) exercise effects absent
from the seeded studies. These are outcomes for the specified waveforms
and seeds. They do not attribute any particular impairment to either file.

| Effect | Input and observed behavior |
| --- | --- |
| Separated cells | PCI 127 and 302 both survive 2,192 samples apart at equal power or with the second 10 dB weaker. At equal power both survive 512 samples apart. Nine non-overlapping blocks return eight peaks. |
| Collisions | At equal power, 127 + 128 gives ambiguous PSS and 127 + 301 gives ambiguous SSS. A 6 dB lead recovers 127. Inverting 301 at equal power cancels the shared PSS. |
| Repetition | With +3 dB AWGN (seed 51001) and +3,750 Hz CFO, PCI 127 repeats at 36 and 153,636. |
| LO leakage | Pure DC of 100 scores below 0.03. Real DC at 1× useful PSS RMS biases CFO positive, 2× leaves only PSS and 5× hides both. |
| Clock drift | At 1.000020 TX samples per RX sample the spacing falls to 153,597. Within one block +1,000 ppm preserves PCI 127 and +3,000 ppm leaves only PSS. |
| CFO beyond the grid | At +15 kHz, refinement from +7.5 kHz recovers PCI 127 within 1 Hz. At +18 kHz no peak passes. |
| Adjacent traffic | QPSK on all 272 bins outside −120..119 (seed 51002) adds power to the PSS denominator. At +6 dB relative to useful PSS power PCI 127 survives. At +8 dB no peak passes. |

## Bugs caught along the way

### Search and calibration

- FFT roundoff put the later of two tied starts first. Suppression erased
  the earlier start, the only one with room for SSS. The search now scores
  near ties directly before suppression and at the retention cutoff. The
  [detector test](../src/pss_detector.zig) repeats 508 samples to tie
  starts 36 and 544. It requires PCI 128 at 36.
- The FFT path divided by energy before checking the floor. Silent windows
  could produce 0/0. It now rejects low energy before division. FFT parity
  tests cover silence and both sides of the energy gate. The CLI silence
  test requires an empty report.
- A finite `f64` input could overflow an intermediate FFT score. Treating
  that score as zero discarded a valid peak. Non-finite energies or scores
  now trigger direct scoring. The extreme-scale test multiplies a PSS by
  `2.692098214342373e154` and requires one fallback and a score within
  `1e-12` of one.
- Converting an extreme signed tone bin to floating point lost low bits
  and generated the wrong frequency. The generator now wraps the integer
  modulo 512 first. The [signed-bin test](../src/generator.zig) compares
  extreme bins with their small aliases.
- With zero gain, `--snr-db` computed zero reference power and silently
  added no noise. The generator now rejects nonpositive reference power.
  The invalid-noise unit test and CLI option test expect `InvalidSnr`.
- Noise-only captures rarely reached SSS, leaving its noise threshold
  untested. The evaluator now injects PSS alone into noise on disjoint
  seeds. All `eval` profiles check for invented PCIs. Seeds 1100–1120
  produced 21 PSS hits, a maximum SSS score of 0.0670 and no PCI.
- Checking only PSS identity 1 suggested over 2× headroom above the clean
  pre-prefix sidelobe. Identity 2 reaches 0.07782, so the ratio is 1.93×.
  The [sidelobe test](../src/root.zig) scans all starts before the prefix
  for all three identities and checks the measured maxima against the gate.

### Files and reports

- `iq.readSamples` multiplied an unchecked sample offset by eight in
  `usize`. A large offset could overflow before the read. The loader
  bounds the entire interval and forms the byte offset in `u64`.
  The [I/Q test](../src/iq.zig) tries a nonempty read at the sample cap
  and at `maxInt(usize)` and expects `CaptureTooLarge` before I/O.
- Opening a named pipe before checking its type could wait forever for
  a writer. The loader checks file type before open. Zig's exclusive
  reader limit also rejected exactly 64 KiB of JSON. The size check keeps
  the inclusive cap and the reader allows one extra byte. The [CLI file
  boundary test](../tests/cli_test.zig) covers a FIFO and both 65,536
  and 65,537 bytes.
- `compare` counted extras while searching for the match. Reordering
  candidates could change false alarms. It now chooses the match first,
  then counts the rest. The CLI test swaps a PCI and a PSS-only candidate
  and requires the same result. A second test checks ties by sample index.
- Reports could claim a PCI with missing or contradictory SSS evidence.
  Validation now checks the status against the window, scores, margins
  and identity arithmetic. The CLI test mutates a valid report and
  requires rejection of inconsistent or incomplete fields.
- A multi-channel SigMF file could interleave channels into one invalid
  time series. The converter checks `core:num_channels` before conversion,
  defaulting to one only when absent. The [SigMF test](../tools/convert_capture.zig)
  rejects zero and two channels and accepts single-channel metadata.

### Terminal and build

The snapshot test runs with `-Dtui=true`. The key sequences and shortcut
checks below are manual regression checks.

- Opening an HTML snapshot for truncation could overwrite the input or
  a symlink target. Exclusive creation now fails on an existing path.
  The [snapshot test](../src/tui/main.zig) verifies that the file and
  symlink target keep their original bytes.
- A partial escape sequence could stall the parser while playback paused.
  The poll loop now wakes after 50 ms to discard incomplete input. Pause,
  press Escape, wait more than 50 ms and press `q`. The terminal must exit.
- Escape followed immediately by Ctrl-C could turn the interrupt into a
  modified key. The loop now checks byte 3 before parsing. Send those
  two bytes together and check that the shell regains its normal settings.
- The `tui` shortcut could reuse a staged executable after a source edit.
  The nested build now runs on each invocation. Both shortcuts also pass
  the requested CPU, which they previously dropped. Build `tui` twice
  with a visible source change in a scratch copy and verify the second
  binary reflects it. Run `zig build tui -Dcpu=baseline --verbose` and
  check the nested command for `-Dcpu=baseline`.

## Module layout

| File | Responsibility |
| --- | --- |
| `src/root.zig` | Profile, cell-ID arithmetic and public module exports |
| `src/complex.zig`, `src/dft.zig` | Scalar complex arithmetic, direct transforms and signed bins |
| `src/fft.zig` | Natural-order radix-2 FFT and mixed-radix correlation transforms |
| `src/nr_sync.zig` | PSS and SSS signs, subcarrier placement, symbols, conjugates and energies |
| `src/generator.zig`, `src/iq.zig` | Deterministic waveform generation and explicit binary conversion |
| `src/pss_detector.zig` | PSS scoring and peak selection, OFDM extraction and SSS identification |
| `src/pbch.zig`, `src/pbch_polar.zig` | MIB packing, DM-RS, QPSK, rate matching, Polar coding and CRC-24C |
| `src/manifest.zig`, `src/compare.zig` | Schemas, validation, report formatting and truth evaluation |
| `src/main.zig` | CLI parsing, file I/O and allocations from the command's arena |
| `src/wasm.zig` | Freestanding receiver, bounded I/Q input and JSON diagnostics |
| `src/capture_io.zig` | Manifest and I/Q loading, regular-file checks and exclusive metadata writes |
| `src/tui/main.zig`, `src/tui/terminal.zig` | Demo options, output selection and Linux terminal lifetime |
| `src/tui/scenarios.zig`, `src/tui/telemetry.zig` | Seeded captures, observed search, diagnostics and truth comparison |
| `src/tui/model.zig`, `src/tui/view.zig` | Playback, controls, text reports and responsive charts |
| `src/tui/palette.zig`, `src/tui/rabasse.zig`, `src/tui/particles.zig` | Terminal colors and animated bench |
| `src/tui/html.zig` | Standalone snapshots of the same screen cells |
| `tools/generate_independent_fixtures.zig` | Independent reference vectors, carrier sums and byte checks |
| `tools/study.zig`, `tools/evaluate_study.zig` | Seeded noise, SNR, CFO and multipath measurements |
| `tools/generate_plots.zig` | SVG rendering and byte checks for fixture diagnostics, studies and saved timings |
| `tools/bench.zig` | Deterministic capture profiling, CPU timing and direct parity checks |
| `tools/convert_capture.zig` | Regular file selection, slicing and SigMF checks |
| `tools/capture_sdr.zig` | Receive-only pipe and deterministic ADC simulator |
| `tools/iq_pipeline.zig` | Pair decoding, DC and clipping statistics, mixing, decimation and capture files |
| `tools/sample_ssb.zig` | Fractional-time SSB sampling for simulation and clock drift tests |
| `tests/real_world_test.zig` | Synthetic interference, repetition, oscillator and clock errors |
| `tests/sdr.zig` | Shared test receiver and cell parameters |
| `tests/cli_test.zig` | Integration tests against the built CLI |
| `build.zig`, `build.zig.zon` | Package inputs, executable, compile checks and test graph |

The core runs synchronously on borrowed slices. The caller owns the sample
buffer, templates, scratch space and result array. No DSP routine opens a
file, reads a clock or consults the evaluator.
