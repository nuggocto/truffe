# Receive-only SDR capture

## Decision

Keep hardware control in an external receiver program. It chooses the
device, tunes it and writes raw I/Q to a pipe. Truffe reads a bounded
number of pairs synchronously. The capture tool has no radio handle,
vendor library, device control interface or path to send samples to
hardware. It writes files and a JSON summary. The default build needs
only Zig and its standard library.

The simulator implements the same byte reader as stdin. It samples one
SSB at the input rate and applies frequency offset, seeded noise, DC
bias and ADC quantization. Feeding those bytes through the real input
decoder catches scale, signedness and byte-order errors that passing a
complex slice directly to detection would miss.

The file converter and capture tool share the mixer, centered decimator
and schema 3 writer. Only the converter checks SigMF and requires a
complete requested file slice. A pipe may end early between pairs.
Receiver provenance goes in a separate file so the detector sees the
same manifest as it does for a recorded capture.

## Consequences

Subtracting each input block's mean before mixing removes leakage at
the original receiver center without buffering or replaying the pipe.
It can attenuate genuine energy near DC and introduce steps between
blocks. The option defaults to off. The simulator retains one oversampled
block, and the pipeline keeps a fixed input chunk and filter history.
The 16 MiB limit applies after decimation.

A pipe cannot tell the receiver about dropped samples, tuning errors
or clock drift. The [capture examples](../book.md#receive-only-sdr-capture)
document the rates and formats the producer must supply. The tests
compare pipe and file output byte for byte and recover PCI and SFN with
valid CRCs on both profiles. They do not measure USB throughput or
verify a physical receiver.
