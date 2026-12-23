# Truffe book

Truffe finds the first useful sample of a 5G NR primary synchronization
signal (PSS) in an offline I/Q capture. It uses the secondary synchronization
signal (SSS) to recover a candidate physical cell identity (PCI) when the
evidence is strong enough. The receiver searches for carrier-frequency offset
(CFO) between −7,500 and +7,500 Hz. It has no channel equalizer. Cells can
reuse a PCI.

## Toolchain and workflow

- **Compiler:** Zig `0.17.1` on Linux x86_64 (`minimum_zig_version = "0.17.1"` in
  `build.zig.zon`, exact `0.17.1` pinned in `.github/workflows/ci.yml`).
- The CLI, tests and fixture generator use only Zig and its standard library.
  The tests run offline.
- **License:** Apache-2.0.

Common commands:

```sh
zig fmt --check .          # verify canonical formatting
zig build check            # compile the CLI, tools and tests
zig build test             # run unit tests, fixture checks and CLI tests
zig build fixtures:check   # check stored fixture bytes without writing
zig build fixtures         # regenerate reference vectors and captures
zig build eval -Doptimize=safe  # run the seeded 5 ms study
zig build eval:20ms -Doptimize=safe  # run the seeded 20 ms study
zig build bench -Doptimize=fast      # profile the 20 ms detector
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
mise run eval              # measure detection and multipath in safe mode
mise run eval:20ms         # measure 20 ms detection in safe mode
mise run bench:safe        # profile with safety checks
mise run bench             # profile in fast mode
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
signed 15 kHz bin, defaulting to 1. Options follow the path arguments.
All four commands write JSON to stdout by default and accept `--format csv`.
Save JSON for `compare`.
Use `--help` for syntax and `--version` for the package and standards editions.

Exit code 0 means the command completed, including an empty result or a
comparison with misses. Code 2 indicates a command or option parsing error.
Code 1 indicates an input, generation or I/O error. Diagnostics go to stderr.

### Synthetic channels and SNR

For `pss`, `pss_sss` and `ssb`, the generator builds the clean waveform
including gain, PSS boost and prefixes. It then applies these operations in order.

1. Up to 16 CLI taps use `--tap DELAY:RE,IM`. Delays are nonnegative whole
   samples. Divide every complex gain by `sqrt(sum |h|²)`, then sum delayed
   copies of the input. The causal filter walks backwards to preserve unread
   inputs. Samples outside the capture are zero and the tail is truncated.
   Tap power must be positive. Omitting taps leaves the channel flat.
2. `--cfo-hz f` multiplies sample `i` by `exp(+j 2π f i / 7680000)` from the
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

All reports and manifests use `schema_version = 3`. The CLI rejects unknown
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
`inspect` and `detect` need only this manifest and its samples.
Both decode up to 8,192 pairs per read using a 64 KiB byte buffer.
`inspect` accumulates energy and peak power in sample order and reuses a
128 KiB decoded buffer. `detect` keeps one contiguous complex `f64` array
(2,457,600 bytes at 20 ms). Its template bank, correlator and workspace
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

The JSON reports use the following fields. CSV uses the same names in the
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
The coarse CFO must belong to the seven-point grid. The refined estimate
must be finite and within 15,000 Hz of that hypothesis.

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
immediately before the useful start for the Case-A occasion. For a useful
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

Each of three PSS identities has seven pre-rotated conjugates at
−7500, −5000, −2500, 0, +2500, +5000 and +7500 Hz. At an offset, equal
scores favor the lower grid index, then the lower identity. The competing
score is the strongest *other identity across the whole grid*. A second
frequency for the same identity cannot disqualify a mid-grid signal.
The frozen PSS threshold is 0.15. Global selection takes
up to eight peaks in descending score order, breaking ties by earlier index
and then smaller identity. Selected starts must be at least 512 samples apart.
See [the peak selection decision](decisions/0001-global-peak-selection.md).

Each selected peak gets a fine CFO estimate. Correlate each half of the
useful PSS against the winning template to obtain `c0` and `c1`. Add
`arg(c1 × conj(c0)) × 7680000 / (2π × 256)` Hz to the coarse hypothesis.
Derotate by that estimate and repeat with the unrotated reference to reduce
bias from uneven energy in the halves. A zero or non-finite product or an
estimate outside the pull-in interval leaves the coarse value in place.

Only PSS peaks scoring at least twice their runner-up go on to SSS.
Starting 1,096 samples after each useful PSS start, the receiver multiplies
sample `k` of the 512-sample SSS window by `exp(−j 2π cfo_hz k / 7680000)`.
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

## Seeded 20 ms study

`mise run eval:20ms` uses Zig 0.17.1 in `safe` mode on x86_64 Linux.
The study passes 153,600 complex `f64` samples to the detector, giving
153,089 complete windows per capture. The FFT search used zero fallback
windows across 402 captures. The same runner accepts `--profile 5ms`
(default) or `--profile 20ms` after `zig build eval -Doptimize=safe --`.
The longer profile has separate seeds and omits the paired multipath study.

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

## Release profiling

These runs used Zig 0.17.1, the native x86_64 Linux target on an Intel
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
between the 75th and 25th percentile wall times. Throughput and speedup
use median wall time. The offline ratio divides 20 ms of capture by search
time. It excludes file I/O and initialization and gives no real-time SDR
guarantee.

| Mode | Input | Search | Wall ms | CPU ms | IQR ms | Min ms | Max ms | MS/s | Offline | vs direct |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| safe | SSB | Direct | 692.007123 | 685.975944 | 9.072213 | 681.642864 | 698.933741 | 0.2220 | 0.0289× | 1.00× |
| safe | SSB | Scalar FFT | 18.555038 | 18.383037 | 0.463505 | 18.055742 | 19.273311 | 8.2781 | 1.0779× | 37.29× |
| safe | SSB | SIMD FFT | 8.365536 | 8.271705 | 0.246348 | 8.200611 | 8.754295 | 18.3610 | 2.3908× | 82.72× |
| safe | Noise | Direct | 673.351480 | 669.775012 | 0.082949 | 673.312855 | 673.445713 | 0.2281 | 0.0297× | 1.00× |
| safe | Noise | Scalar FFT | 17.976751 | 17.868970 | 0.127197 | 17.840829 | 18.292585 | 8.5444 | 1.1125× | 37.46× |
| safe | Noise | SIMD FFT | 8.203356 | 8.148689 | 0.029075 | 8.145477 | 8.477865 | 18.7240 | 2.4380× | 82.08× |
| fast | SSB | Direct | 685.002873 | 683.310209 | 2.714154 | 683.306841 | 696.783917 | 0.2242 | 0.0292× | 1.00× |
| fast | SSB | Scalar FFT | 18.322991 | 18.267319 | 0.027175 | 18.242473 | 18.773723 | 8.3829 | 1.0915× | 37.38× |
| fast | SSB | SIMD FFT | 8.364675 | 8.346137 | 0.024343 | 8.334089 | 8.530037 | 18.3629 | 2.3910× | 81.89× |
| fast | Noise | Direct | 683.894484 | 682.359162 | 0.154835 | 683.567506 | 685.010223 | 0.2246 | 0.0292× | 1.00× |
| fast | Noise | Scalar FFT | 18.232969 | 18.185402 | 0.114057 | 18.191093 | 18.582035 | 8.4243 | 1.0969× | 37.51× |
| fast | Noise | SIMD FFT | 8.294897 | 8.270855 | 0.024989 | 8.275361 | 8.380922 | 18.5174 | 2.4111× | 82.45× |

Each stage cell gives wall / CPU milliseconds per capture unless marked
per peak. The search processes 100 blocks. Stage timings come from a
separate instrumented run, so clock overhead and independent medians keep
them from summing to the full search time. Read timings use an open,
recently written file and include decoding. The fine CFO and SSS entries
are per peak, measured in batches of 1,000. Noise produced no candidates.

| Operation | safe SSB | safe noise | fast SSB | fast noise |
| --- | ---: | ---: | ---: | ---: |
| Cached read + decode | 0.225262 / 0.225738 | 0.103363 / 0.102204 | 0.215869 / 0.215094 | 0.101691 / 0.101714 |
| Unpack + block energy | 0.183945 / 0.183029 | 0.183039 / 0.182320 | 0.168596 / 0.167754 | 0.167009 / 0.166257 |
| Window energy | 0.190122 / 0.189724 | 0.189953 / 0.189503 | 0.183671 / 0.183285 | 0.183629 / 0.183157 |
| Forward FFTs | 0.251070 / 0.251269 | 0.250279 / 0.250258 | 0.257034 / 0.257009 | 0.256466 / 0.256591 |
| Products, inverse FFTs and max scan for all 21 hypotheses | 7.662975 / 7.611586 | 7.643936 / 7.606031 | 7.778295 / 7.762635 | 7.767011 / 7.751013 |
| Suppression and direct rescore | 0.004788 / 0.004796 | 0.000274 / 0.000263 | 0.004754 / 0.004757 | 0.000234 / 0.000227 |
| Two-pass fine CFO per peak | 0.002719 / 0.002713 | - | 0.002756 / 0.002752 | - |
| SSS extraction and 336 scores per peak | 0.041628 / 0.041384 | - | 0.042227 / 0.042139 | - |

One cold template and spectrum initialization took 0.321290 / 0.319145 ms
in `safe` and 0.643370 / 0.642648 ms in `fast`. Pre-rotation leaves 0 ms
of coarse CFO mixing during search. Linux peak RSS for the whole profiler
was 12,488 KiB in `safe` and 8,328 KiB in `fast`. The process also keeps
the direct scratch array, both FFT banks and the encoded capture.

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

The six full blocks follow [TS 38.211 sections 5.2.1, 7.3.3, 7.4.1.4 and 7.4.3](https://www.etsi.org/deliver/etsi_ts/138200_138299/138211/17.11.00_60/ts_138211v171100p.pdf).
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
| `pci127_ssb_cfo_pos3750_idx4096` | `candidate_pci` | 0.5 + 0.25j | 1 | 8192 |
| `pci502_ssb_cfo_neg7500_idx400` | `candidate_pci` | 0.6 - 0.3j | √2 | 3072 |

The last two recordings rotate the direct carrier sums at +3,750 and
−7,500 Hz respectively, including each prefix at its own sample position.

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
| `src/fft.zig` | Natural-order radix-2 FFT and mixed-radix correlation transforms |
| `src/nr_sync.zig` | PSS and SSS signs, subcarrier placement, symbols, conjugates and energies |
| `src/generator.zig`, `src/iq.zig` | Deterministic waveform generation and explicit binary conversion |
| `src/pss_detector.zig` | PSS scoring and peak selection, OFDM extraction and SSS identification |
| `src/manifest.zig`, `src/compare.zig` | Schemas, validation, report formatting and truth evaluation |
| `src/main.zig` | CLI parsing, file I/O and allocations from the command's arena |
| `tools/generate_independent_fixtures.zig` | Independent reference vectors, carrier sums and byte checks |
| `tools/evaluate_study.zig` | Seeded noise, SNR, CFO and multipath measurements |
| `tools/bench.zig` | Deterministic capture profiling, CPU timing and direct parity checks |
| `tests/cli_test.zig` | Integration tests against the built CLI |
| `build.zig`, `build.zig.zon` | Package inputs, executable, compile checks and test graph |

The core runs synchronously on borrowed slices. The caller owns the sample
buffer, templates, scratch space and result array. No DSP routine opens a
file, reads a clock or consults the evaluator.
