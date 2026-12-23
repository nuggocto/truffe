---
tags: [zig, learning, project, truffe, amarisoft, 5g, nr, dsp, synchronization]
created: 2026-11-05
updated: 2026-12-22
status: planning
license: Apache-2.0
domain: truffe.nuggocto.com
domain_status: planned
---

# Truffe

An offline 5G NR synchronization-signal receiver in Zig. Given a file of complex
radio samples and a declared waveform profile, find a primary synchronization
signal (PSS), estimate its timing and frequency offset, and use the secondary
synchronization signal (SSS) to recover a candidate physical cell identity
(PCI).

PSS is a known short pattern used to find a cell and its timing. SSS is a second
pattern that, together with PSS, identifies one of 1,008 PCIs. A PCI is reused
between cells and does not identify or authenticate an operator.

No implementation exists yet. Start with a tiny noiseless file on one Linux
host. The first useful result is a PSS detector; the next recovers a PCI. No
SDR, antenna, or proprietary toolbox is required. A later phase runs on one real
recorded capture (which can be a published one). The portfolio motivation is a
future Amarisoft application: numerical validation and CPU measurements matter
for a software physical layer.

**Release:** `0.1.0`, when every phase of the roadmap is done. Earlier
milestones are numbered `0.0.x` after their phase (`0.0.1` is the scalar PSS
detector).

**Type:** learning.

## First experiment: PCI 127

Keep sequence checks and waveform tests separate so matching bugs in your own
generator and receiver cannot hide each other.

1. Check all three 127-element PSS sequences against independent exact `-1/+1`
   vectors from the 3GPP spec or an external reference.
2. Check small direct DFTs of an impulse, a constant, and positive/negative
   complex tones to lock down transform signs, bin order, and scaling.
3. Run on a noiseless PSS/SSS-only capture with `N_ID_2 = 1`, `N_ID_1 = 42`,
   gain `0.5 + 0.25j`, and zero CFO. Expected PCI is `3 * 42 + 1 = 127`.

Place the first useful PSS sample (after its cyclic prefix) at zero-based
complex-sample index 4096, and include enough samples to cover the full SSS
window. Keep the ground truth in a separate evaluator manifest so the detector
never reads it. The detector should recover index 4096 and PCI 127 with a
normalized PSS score near 1, and produce no detection on silence.

## First uncertainty to resolve

Get independent sequence and waveform fixtures before optimizing anything. A
self-generated round trip cannot prove your NR mapping or timing is right.
Generate reference vectors and a complete-SSB waveform from a pinned commit of
the open srsRAN Project or OpenAirInterface (checking license terms before
committing generated files, or committing a regeneration script). If a generator
disagrees with 3GPP TS 38.211, the spec wins.

## What to learn

Learn only the math needed for each stage:

1. Zig slices, explicit allocation, error handling, tests, and reading binary
   IQ files.
2. Complex sinusoids, amplitude/phase, sample rate, conjugation, and
   correlation. Detect a known sequence in empty samples first.
3. DFT/FFT bin order and scaling, OFDM subcarriers, cyclic prefixes, and
   frequency-domain vs. time-domain IQ.
4. NR PSS/SSS sequences and PCI calculation; then timing offset, AWGN,
   carrier-frequency offset (CFO), and multipath.
5. Detection thresholds, misses, false alarms, numerical error, and fast
   FFT-based correlation.

No need to learn channel coding or build a full modem first.

## Technical stack and shape

| Area | Planned choice |
| --- | --- |
| Language | Zig (pin exact version when starting) |
| Build | Single Zig package (`build.zig`, `build.zig.zon`), Linux x86_64 first |
| DSP baseline | Scalar complex `f64` kernels, small direct DFT oracle, fixed radix-2 FFT |
| Optional speedups | Qualify `f32`/SIMD or an FFT library only after profiling shows a need |
| Input | Small metadata manifest + interleaved little-endian `f32` I/Q file, loaded into memory (a 20 ms capture is ~1.17 MiB) |
| Interfaces | Headless CLI (`generate`, `detect`, `inspect`, `compare`) with JSON/CSV output |
| Dependencies | Standard library first |
| Presentation | Static Astro landing/demo site on Cloudflare Pages (`truffe-site`) |

```text
independent reference vectors -----------------> numerical checks

generator -> waveform -> impairments -> IQ file + separate truth
                                           |
manifest -> profile -> load IQ -> PSS time/CFO search
                                           |
                   CFO correction -> OFDM extract -> SSS search
                                           |
                   threshold/margin check -> candidate PCI + evidence

evaluator reads truth + detector output -> misses / false alarms / error
```

Keep it synchronous and single-threaded. Core DSP functions borrow slices and
write into caller-provided buffers. No worker threads, SDR callbacks, or FFI
needed.

## Supported NR profile and non-goals

| Assumption | Initial choice |
| --- | --- |
| Waveform profile | FR1, 15 kHz SSB subcarrier spacing, normal CP; 7.68 MS/s, 512-point FFT (`Fs / Nfft = 15 kHz`) |
| Frequency placement | One declared placement and search region |
| Timing | Unknown capture offset; one Case-A SSB occasion |
| CFO | Zero first, then a finite search grid (`-7,500..+7,500 Hz`) |
| Channel | Flat complex gain first; later a short multipath study |
| Signal content | PSS/SSS-only teaching fixture first, then independent complete SSBs (with PBCH/DM-RS present) |

Pin a specific 3GPP TS 38.211 and TS 38.213 edition before coding (planning
reference: Release 17 v17.11.0).

- An SS/PBCH block spans 240 subcarriers and 4 OFDM symbols. PSS and SSS each
  use 127 elements on SSB-local subcarriers 56..182 (PSS in symbol 0, SSS in
  symbol 2).
- Three PSS identities (`N_ID_2 = 0..2`) and 336 conditional SSS hypotheses
  (`N_ID_1 = 0..335`) give `PCI = 3 * N_ID_1 + N_ID_2` (`0..1007`).
- PSS alone only gives `N_ID_2` and timing, not a full PCI.
- Follow exact NR cyclic prefix lengths instead of an approximate symbol length.

`0.1.0` excludes PBCH/MIB/SIB decoding, polar/LDPC coding, registration, user
traffic, MIMO, beam tracking, uplink, real-time SDR streaming, and transmission.

## DSP and detection design

- **Conventions:** Lock down complex multiplication, conjugation, DFT sign,
  inverse scaling, signed-bin wrapping, and CP insertion/removal once and test
  them against small hand-worked examples.
- **Input validation:** Read little-endian `f32` I/Q pairs explicitly (never
  reinterpret structs), cap file size (e.g., 16 MiB), and reject truncated
  pairs, NaN/Inf, or unsupported profiles.
- **PSS metric:** Use normalized correlation
  `|sum(x[n] * conj(r[n]))|^2 / (sum(|x[n]|^2) * sum(|r[n]|^2))` with a minimum
  energy gate so silence never divides by zero or produces fake peaks.
- **Thresholds and evaluation:** Noise always has a maximum, so require an
  energy gate, a calibrated threshold, and a peak-vs-runner-up margin. Calibrate
  thresholds on one set of fixtures and evaluate on a separate held-out set,
  reporting false alarms per capture (since longer searches test more offsets).
  Keep ambiguous/weak results explicit instead of guessing a PCI.
- **CFO search:** Over a 512-sample correlation, a 1,250 Hz residual costs only
  ~2% of the normalized score, so 2,500 Hz coarse steps (7 hypotheses across
  `-7.5..+7.5 kHz`) are enough for detection. Refine accepted candidates with
  split-half PSS correlation (256 vs. 256 samples, ±15 kHz pull-in; optionally
  compare against 36-sample CP correlation).
- **SSS extraction:** Under Case-A at 7.68 MS/s (CP = 40 samples on symbols 0
  and 7, CP = 36 on others), SSS useful-start sits 1,096 samples after PSS
  useful-start (1,608 samples of lookahead total). Apply CFO correction, run the
  512-point FFT, grab the 127 bins, and run **non-coherent** normalized
  correlation against the 336 SSS sequences so residual phase rotation (~1.12
  rad at 1,250 Hz over 1,096 samples) does not kill detection. If SSS fails or
  the window is truncated, report `PssOnly` or `IncompleteWindow` instead of a
  fake PCI.
- **Linear FFT correlation:** Zero-pad properly so FFT correlation is linear,
  not circular, and check it directly against scalar correlation on short
  fixtures. Keep scalar `f64` as the numerical baseline before trying `f32` or
  SIMD.
- **Memory layout:** Loading an entire 20 ms capture takes ~1.17 MiB (~2.34 MiB
  as `f64` complex). Load the file into a contiguous buffer rather than adding
  streaming overlap complexity unless you ever target multi-gigabyte captures.
  Keep ground truth strictly outside the detector.

## Typical capture sizes

| Parameter | Working size |
| --- | --- |
| Sample rate / FFT | 7.68 MS/s / 512 points |
| Max IQ file | 16 MiB |
| Evaluation captures | 5 ms (38,400 samples) in Phase 3; 20 ms (153,600 samples) in Phase 4+ |
| CFO grid | 0 Hz initially; later `-7,500..+7,500 Hz` in 2,500 Hz steps (7 hypotheses) |
| Retained candidates | Up to 8 non-overlapping peaks |

## Build roadmap

### Phase 1 — Scalar PSS detection, `0.0.1`

- [ ] Set up the Zig package, Apache-2.0 license, CI, and pinned TS
      38.211/38.213 editions. Gather independent exact PSS/SSS vectors and
      verify access to a real 15 kHz SCS FR1 OTA capture for Phase 5.
- [ ] Implement PSS generation, scalar `f64` complex ops, direct correlation,
      energy/score gating, and a tiny zero-CFO test waveform generator.
- [ ] Detect all three `N_ID_2` identities across unknown offsets and complex
      gains, reporting sample index, `N_ID_2`, score, and `PssOnly` status.
- [ ] Test silence, impulse, unrelated tone, wrong profile, truncated files,
      and NaN/Inf inputs, plus independent fixtures through the CLI.

**Done when:** the CLI finds known PSS signals at expected sample indexes and
rejects negative fixtures cleanly.

### Phase 2 — OFDM extraction and SSS identification, `0.0.2`

- [ ] Implement a fixed 512-point radix-2 FFT and validate it against a small
      direct DFT (signs, scaling, bin order, Parseval energy, inverse round
      trip).
- [ ] Extract the SSS symbol at the exact Case-A offset, search all 336
      hypotheses with non-coherent normalized correlation, apply a separate SSS
      threshold/margin, and report candidate PCI.
- [ ] Pass PCI 127 and noiseless checks over all 1,008 PCIs, plus missing-SSS
      and competing-distractor cases.
- [ ] Test against independent complete-SSB IQ fixtures (including PBCH energy).

**Done when:** the receiver identifies cells blind from IQ samples without
inventing a PCI when SSS is missing or ambiguous.

### Phase 3 — Impairments and calibrated detection, `0.0.3`

- [ ] Add AWGN, arbitrary gain/phase, timing offsets, and CFO to the synthetic
      generator with an explicit SNR definition.
- [ ] Implement the 7-point coarse CFO grid and split-half PSS fine-CFO
      estimator (test both signs, on-grid, between-grid, and edge offsets).
- [ ] Calibrate thresholds on 5 ms captures, freeze them, and evaluate on a
      separate held-out set across SNR/CFO sweeps and noise-only captures.
- [ ] Report detection, miss, wrong-PCI, false-alarm, timing-error, and
      CFO-error numbers.
- [ ] Run a short multipath study (declared tap delays/gains) documenting where
      an unequalized SSS detector starts to break down.

**Done when:** detection quality and false-alarm rates are measured honestly on
held-out data.

### Phase 4 — Fast FFT correlation and 20 ms profile, `0.0.4`

- [ ] Implement zero-padded linear FFT correlation and verify candidates and
      scores match direct correlation within a declared tolerance.
- [ ] Calibrate and evaluate the 20 ms search profile on held-out captures.
- [ ] Profile an optimized release build, separating correlation time from I/O,
      CFO mixing, and SSS search.
- [ ] Add `f32`/SIMD or an external FFT backend only if profiling justifies it,
      verifying tolerances and detection quality stay intact.

**Done when:** FFT correlation matches the direct reference and runs the 20 ms
profile cleanly with measured CPU numbers.

### Phase 5 — One real recorded capture, `0.0.5`

- [ ] Obtain one over-the-air recording of a 15 kHz SCS FR1 cell (published or
      authorized receive-only capture) and record its source, center frequency,
      sample rate, and format.
- [ ] Convert/resample to the supported 7.68 MS/s profile outside the detector
      (e.g., via SigMF or raw conversion) and record the exact settings.
- [ ] Run the frozen detector unchanged. Note corroborating evidence such as the
      same PCI repeating at the SSB period.
- [ ] List real-world effects missing from synthetic tests (neighboring cells,
      DC offset, sample-rate drift) and turn each into a synthetic test case.

**Done when:** the unchanged receiver identifies a cell in a real capture with
corroborating evidence, or clearly explains and reproduces why it failed.

### Phase 6 — Portfolio release, `0.1.0`

- [ ] Freeze the profile, schemas, fixtures, thresholds, and `0.1.0` binary.
- [ ] Document the architecture, annotated correlation plots, held-out quality
      curves, direct vs. FFT CPU benchmarks (noting that faster-than-realtime
      offline is not a real-time SDR claim), and bugs caught along the way.
- [ ] Verify a clean Linux build and README reproduction steps from scratch.

**Done when:** another Linux user can reproduce the sequence checks, blind
fixtures, quality curves, real-capture result, and benchmarks without hardware
or proprietary software.

### Presentation, after `0.1.0` — Astro landing page and browser demo

Companion site in its own `truffe-site` repository; does not block `0.1.0`.

- [ ] Build a static Astro + plain CSS site for Cloudflare Pages with a short
      explainer (`samples -> PSS -> timing/CFO -> SSS -> PCI`), local install/run
      instructions, changelog, GitHub link, and Rabasse artwork.
- [ ] Export a handful of recorded synthetic runs from `0.1.0` (clean PCI 127,
      noisy, CFO-shifted, noise-only) so visitors can step through precomputed
      correlation peaks and reveal ground truth. Label clearly as precomputed
      examples, not live in-browser DSP.
- [ ] Publish at `https://truffe.nuggocto.com` and verify the PCI 127 demo
      and GitHub link over HTTPS.

## Optional work after `0.1.0`

- A second sample-rate / SSB-spacing profile (e.g., 30 kHz SCS) with independent
  fixtures.
- Additional real recordings.
- Receive-only SDR capture as a separate hardware phase.
- PBCH decoding or multipath equalization as follow-up projects.
- Optional WebAssembly experiment for the demo site.

## Name, art brief, and domain notes

Truffe is French for truffle: finding something hidden from a faint trace. Use
`truffe` for the package and CLI.

Artwork follows a working receiver. **Rabasse** (Provençal for truffle) is a
small pink-and-tan truffle pig with dark-tipped ears, a curious snout, and an
indigo neckerchief fastened by a pale-jade wave pin, inspecting a correlation
peak on graph paper with a sample ruler. Use the snout, one folded ear, and the
wave pin for the icon.

Test the demo on a preview build, then add `truffe.nuggocto.com` under
[Custom domains](https://developers.cloudflare.com/pages/configuration/custom-domains/)
in the `truffe-site` Cloudflare Pages project.

## References

- [Amarisoft](https://amarisoft.com/) and [jobs](https://amarisoft.com/jobs)
- [3GPP TS 38.211: physical channels and modulation](https://www.3gpp.org/dynareport/38211.htm)
- [3GPP TS 38.213: physical-layer procedures for control](https://www.3gpp.org/dynareport/38213.htm)
- [ShareTechnote: PSS](https://www.sharetechnote.com/html/5G/5G_PSS.html) and [SSS](https://www.sharetechnote.com/html/5G/5G_SSS.html)
- [Zig documentation](https://ziglang.org/documentation/)
- [Astro static output](https://docs.astro.build/en/reference/configuration-reference/#output) and [Cloudflare Pages](https://developers.cloudflare.com/pages/configuration/build-configuration/)
