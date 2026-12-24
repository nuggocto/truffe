# Estimate the SSS channel from PSS and decode PBCH separately

## Decision

Keep the existing PSS search, gates and schema 3 report. Let `--equalize`
use the 127 known PSS signs to estimate the channel before SSS scoring.
A three-bin moving average reduces pilot noise. A second-difference
noise estimate limits MMSE gain in channel nulls. Both paths use the
same non-coherent metric, so an inter-symbol phase jump cancels.

Use `decode` for the extra work that requires 2,156 samples from the
useful PSS start. Rank all eight DM-RS hypotheses by lag-one frequency
correlation within symbols 1 and 3. A phase slope across the band can
cancel a coherent sum. Adjacent products retain the local phase change.
Interpolate each symbol independently, with two disjoint spans in symbol
2. Try the second hypothesis if the first fails validation.

One Gold generator supplies the pilots and both scrambling stages.
The encoder and decoder share the bit permutations and rate indices.
The receiver combines repetitions as soft evidence. The CRC-aided
Polar decoder keeps eight paths in two fixed banks. Copying survivors
costs memory bandwidth but keeps branching deterministic and avoids
heap allocation or reference counting. A failed CRC, wrong MIB choice
or inconsistent half-frame leaves the decoded fields empty. A null
generator MIB preserves the original 40 fixture files.

## Evidence

Run `zig build eval -Doptimize=safe -- --equalize` with Zig 0.17.1.
At 0 dB, seven paired trials per channel gave these PCI counts.

| Channel | Known sync before | Known sync after | Blind before | Blind after |
| --- | ---: | ---: | ---: | ---: |
| beyond-CP | 7 | 7 | 7 | 7 |
| dense6 | 1 | 7 | 0 | 0 |
| dense8 | 2 | 7 | 0 | 0 |

Neither dense channel passed the blind PSS gate. The equalizer runs
after that gate. It can also lose evidence on weak signals. Vodafone
PCI 716 at sample 294145 passed only with the default SSS scorer.

Each pair below passed CRC-24C 20 ms apart with half-frame and
intra-frequency reselection bits both zero. Fields use wire values.

| Recording | PCI | SFNs | SSB | k_SSB | Common spacing | Type A | PDCCH config SIB1 | Barred |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Golden Sniffer | 1007 | 642, 644 | 0 | 10 | 0 | 0 | 16 | 1 |
| Orange | 793 | 750, 752 | 5 | 22 | 1 | 1 | 164 | 1 |
| Vodafone | 690 | 584, 586 | 6 | 6 | 1 | 1 | 164 | 0 |

The book gives the [full paired sweep](../book.md#pss-assisted-sss-equalization)
and the hash-checked download and conversion commands for
[Golden Sniffer](../book.md#reproduce-the-measurements) and
[the two 25 ms n78 slices](../book.md#outdoor-n78-recordings-in-murcia).
Those scripts run these commands before removing their temporary directories.

```sh
zig-out/bin/truffe decode "$work/golden/capture.json" --format csv
zig-out/bin/truffe decode "$work/Orange/capture.json" --l-max 8 --format csv
zig-out/bin/truffe decode "$work/Vodafone/capture.json" --l-max 8 --format csv
```
