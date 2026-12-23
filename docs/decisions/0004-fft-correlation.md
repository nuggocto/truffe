# Use overlap-save correlation for the blind PSS search

A 20 ms capture has 153,089 complete windows. The direct search takes
21 complex dot products of length 512 at each offset. Keep that search as
the numerical reference. Use one 2,048-point forward FFT and 21 inverse
FFTs per block in the CLI and the seeded studies.

## Linear correlation

For a template r, the direct bank stores its conjugate. Undo that
conjugation, pad r with zeros to 2,048 samples, transform it and store
`conj(FFT(r)) / 2048`. This costs 672 KiB for 21 spectra. The unscaled
inverse of the product with the input spectrum gives
`sum_k x[(m+k) mod 2048] conj(r[k])`. For starts 0 through 1,536, the last
term reads at most index 2,047. Advance by 1,537, preserving 511 samples.
Pad the final input block and keep only starts with 512 real input samples.

Forward decimation in frequency leaves bins permuted. Both operands use
the same permutation and inverse decimation in time consumes it directly.
This removes the reordering passes. Separate real and imaginary arrays let
adjacent butterflies share vector operations. The scalar and vector paths
share the same radix-2 and radix-4 formulas. The generator and SSS extractor
still use the natural-order 512-point transform.

## Numerical limits

Subtracting a departed impulse from a running sum can erase all the energy
of a weak signal. Instead, form each window from a suffix and a prefix of
adjacent 512-sample chunks. The sum never includes a sample outside the
window. A non-finite block energy sends all its windows through the direct
path so a bad sample cannot contaminate the rest of the block.

FFT roundoff depends on the whole block. Recheck windows below 1e-4 of
block energy, within 1e-9 of the score threshold, within 1e-9 relative
to the energy gate, or with non-finite intermediate energy or scores.
Before suppressing a peak, rescore any remaining offsets within 2e-9 of
its score so FFT rounding cannot flip exact ties into the wrong winner.
Rescore the selected starts directly to recover the winning frequency,
identity and competing evidence, then order them by their direct scores.
Tests allow 1e-12 absolute error in complex correlations and normalized
scores, and 1e-13 relative error in energy.

## Bounded global selection

Keep one score per passing offset. A selected offset covers at most 1,023
distinct starts, counting itself. Seven selections cover at most 7,161.
If there are at least 7,162 entries, the top 7,162 must therefore contain
an eighth eligible offset. With fewer entries, keep all of them. A discarded
entry can only move down in rank as new entries arrive.

Sort at 8,192 entries and retain that prefix. This leaves room for 1,030
more entries between sorts. The fixed workspace trades extra sorts on dense
inputs for bounded storage while preserving the [global suppression
rule](0001-global-peak-selection.md). The direct oracle still sorts the full
set. See the [release measurements](../book.md#release-profiling).
