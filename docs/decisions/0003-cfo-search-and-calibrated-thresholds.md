# Search CFO with a template bank and freeze the 5 ms thresholds

At 7.68 MS/s a 512-sample PSS spans one 15 kHz subcarrier period. A
2,500 Hz step leaves at most 1,250 Hz residual inside the ±7,500 Hz search
range. Seven hypotheses cover that range. The half-step loss in normalized
correlation is about 2% on a clean symbol.

Store 21 rotated conjugates in the caller's PSS templates. The extra 168 KiB
is independent of capture length. Allocate the templates on the heap and
reuse them. Mixing the whole capture at each frequency would require extra
buffers or repeated passes. The bank lets each offset share one direct
window-energy sum across all 21 correlations. The cost is seven times as
many scalar correlations as a zero-offset search.

Keep the highest score per PSS identity across all frequencies. A close
second frequency for the same identity is common between grid points. A
different identity at another frequency can be a real competing signal.
Use the strongest other identity for the 2× margin. Scan in ascending grid
and identity order so ties have a fixed winner.

Refine at most eight retained peaks. The phase difference between 256-sample
halves gives a ±15 kHz residual range. Reuse the winning conjugate on the
first pass, then derotate and repeat against the unrotated reference. The
second pass reduces the bias caused by the uneven PSS envelope. Correct
the SSS window before its FFT. The non-coherent search absorbs any common
phase left by starting the correction at the window boundary.

Freeze the PSS and SSS minimum scores at 0.15 and both identity ratios at
2.0 for 5 ms captures. Keep the energy gates at 1e-12 and 5.12e-10.
The calibration check uses noise seeds 1000 through 1019. Its largest
pre-threshold PSS score was 0.030272. This checks the PSS noise floor
only. Noise alone cannot establish the SSS margin or prove a false-alarm
rate of zero. Keep the held-out noise, burst and multipath trials separate
and leave the gates unchanged when measuring them. A longer search needs
its own calibration because it tests more offsets.

See the [measured results and seed ranges](../book.md#seeded-5-ms-study).
