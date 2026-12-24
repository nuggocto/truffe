# Share the PSS templates across FR1 Case A and Case C

## Decision

Keep one set of time-domain PSS references and one FFT spectrum bank per
correlator. A peak carries a grid index until the receiver needs hertz.
The capture profile supplies the sample rate for frequency refinement,
SSS correction and waveform generation.

Both profiles put the same 127 signs on bins −64 through +62 of a
512-point transform. The seven coarse offsets span half a subcarrier
on either side of zero. For integer `k` from −3 to +3, the offset is
`k × SCS / 6`. Since `Fs = 512 × SCS`, each template rotates by
`k / 3072` cycles per sample. Doubling both rates leaves every
pre-rotated conjugate and its FFT unchanged.

The long prefix changes from 40 samples every seven symbols to 44 every
fourteen. The first SSB occupies symbols 2 through 5 in both cases.
All four prefixes are 36 samples, so SSS starts 1,096 samples after PSS.
Neither prefix pattern changes the useful PSS reference.

## Consequences

One receiver can search captures at either rate without reinitialization.
The same input samples give the same peak index and PCI, with twice the
frequency in hertz under Case C. A regression test runs this experiment
with one correlator and checks both CFO estimators. A future profile with
different normalized offsets or bin placement would need new references.

Schema 3 keeps the full profile name in the capture manifest. Standalone
detection reports omit it, so validation requires every candidate in a
report to fit one common supported coarse grid and refinement bound.

Commercial outdoor n78 verification (Orange PCI 793 and Vodafone PCI 690,
both repeating at 20.000 ms) and exact reproduction commands live in the
[book](../book.md#outdoor-n78-recordings-in-murcia).
