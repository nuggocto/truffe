# Run the receiver in a freestanding WebAssembly module

## Decision

Build the Zig receiver for `wasm32-freestanding` with six C ABI functions
and exported linear memory. The host supplies a profile and either raw
I/Q or synthetic parameters. Synthetic samples pass through the same
little-endian float32 encoding and decoding as a file. Only the profile,
samples and equalization choice reach the blind search.

The FFT search accepts an observer alongside its SSS options. This lets
the module retain the maximum score and index in each of 128 buckets
without running a second search. It computes the detailed CFO and SSS
evidence for the top peak and tries PBCH on the strongest complete PCI
candidate. The CLI decode row preserves pilot evidence when decoding fails.

## Consequences

Each instance owns fixed storage for up to 16,384 complex samples, the
encoded bytes, templates, FFT scratch space and a 32 KiB JSON result.
This bounds the work per call and avoids a host allocator, file system,
clock or WASI runtime. It limits a capture to about 2.13 ms at 15 kHz or
1.07 ms at 30 kHz. Use the CLI for longer recordings. Callers must copy
or consume the result before reusing the instance.

The [host example](../book.md#webassembly-receiver) shows how to read
the result by byte count. Returning JSON costs serialization time but
keeps host code independent of Zig struct layout. A zero length signals
failure. A successful search with no detections still reports the trace.

Both headless CI steps compile the module. Native tests exercise the
exported functions with seeded captures and malformed bytes, so running
the suite requires only Zig. Instantiating the binary in Bun separately
checks its imports and memory interface.
