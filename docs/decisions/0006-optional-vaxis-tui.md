# Optional Vaxis terminal demo

## Decision

Keep the receiver library, headless CLI and their tests on the Zig standard
library. Only the `truffe-tui` executable and its tests import libvaxis.
Pin Vaxis in the package manifest and resolve the lazy dependency only when
`-Dtui=true`. The `demo` and `tui` shortcuts invoke that configuration on
demand. A fresh headless build needs neither Vaxis nor its Unicode tables.

On Linux one thread polls the controlling terminal and a signal descriptor
for resize, interrupt and termination events. Vaxis supplies raw mode, key
parsing and screen rendering. Its normal event loop and POSIX terminal
initializer would create background tasks. Deferred cleanup restores the
cursor, alternate screen, input settings and signal mask. This costs a
Linux-specific adapter. Plain reports and HTML snapshots bypass it.

## Evidence and playback

Each capture goes through one blind FFT search. An optional observer records
the strongest score and its sample index in each of 512 buckets after direct
fallback. The search clock includes that observation. After timing stops,
the demo uses the detector's own scoring and refinement functions on the
strongest retained window to recover the coarse grid, both fine estimates
and the SSS spectrum. The candidate status controls what the demo can claim.
A diagnostic score alone never establishes a PCI.

The display replays those measurements at a fixed pace. Switching scenarios
runs another synchronous search, so input waits for that search to finish.
Replaying, resizing and changing themes reuse the current evidence.

Truth enters the evaluator only after detection. Single-burst and negative
cases use the existing comparison with exact timing. Repetition and collision
show the two injected signals separately because the truth schema describes
at most one burst. No file format or acceptance rule changes.
