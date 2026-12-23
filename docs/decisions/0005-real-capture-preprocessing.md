# Convert SDR recordings outside the receiver

The detector expects a centered 15 kHz SSB at 7.68 MS/s. Golden Sniffer
records a wider channel at 23.04 MS/s with the SSB 7.05 MHz below center.
The PlutoSDR recording already has the required rate and placement, but
stores signed integers. Keep these differences in `tools/convert_capture.zig`
so the same detector, thresholds and file loader handle both recordings and
the existing fixtures. The converter emits only IQ and a capture manifest.
SigMF annotations can corroborate a result afterwards.

## Preserve timing through decimation

Mix at the input rate before reducing the bandwidth. The caller supplies
the SSB reference offset and the oscillator starts at phase zero for each
slice. This preserves relative phase inside the slice and leaves residual
carrier error for the receiver to estimate.

For integer reduction factor D greater than one, use a symmetric
Blackman-windowed sinc with 22D + 1 taps normalized to unity DC gain.
The cutoff of 2.82 MHz lies halfway between the edge of the 3.6 MHz SSB
and the 3.84 MHz output Nyquist limit. At D = 3, 67 taps keep the
amplitude error below 0.0004 through 1.8 MHz and reject aliases by over
70 dB from 3.84 MHz through input Nyquist on the tested 10 kHz grid.

Center the window at source index `start + k × D`. For D = 3 this costs
33 samples of lookahead and avoids an 11-sample delay in reported starts.
Carry the unconsumed window across reads. Pad only the two slice edges
with zeros. Independently filtered slices can differ from a continuous
conversion near their edges. At D = 1 skip the filter entirely.

## Keep the measurements reproducible

Leave DC removal off. Subtracting a mean can change the occupied DC bin
and depends on which samples define that mean. The leakage tests measure
the resulting CFO bias and loss of detection without changing the receiver.

Keep third-party recordings out of git. Their redistribution terms and
provenance vary. The [book](../book.md#real-sdr-recordings) records the
sources, hashes, conversion settings and measured results. Downloading
the files is only necessary to replay those measurements. The standard
test suite uses generated samples and runs offline.
