# Search SSS after selecting PSS peaks

A PSS peak supplies the sample index and one of three identities. Each
identity selects a different set of 336 SSS sequences. Searching at every
passing offset would repeat the FFT and sequence search for neighbors that
global peak selection discards.

Keep the per-window scratch entries limited to PSS evidence. Expand at most
eight selected peaks into report candidates, then reuse one 512-sample
buffer to transform each complete SSS window. Skip the search when the PSS
identities are too close to choose a reliable set of sequences.

This keeps scratch space proportional to the number of windows without
adding SSS fields to every entry. The tradeoff is that SSS cannot promote
a suppressed peak or resolve an ambiguous PSS. Only the evaluator reads
truth, so none of these decisions depend on the expected identity.
