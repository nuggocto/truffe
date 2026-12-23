# Select PSS peaks after scoring the capture

A strong peak can suppress a weaker neighbor that already displaced a valid
earlier peak. For example, take increasing scores at samples 0, 300 and 512.
The middle peak overlaps both others. The correct result keeps 512 and 0.
Replacing peaks as the search advances loses sample 0.

The scalar detector keeps the best passing identity and its competitor per
offset in caller-owned scratch space. It sorts these entries by score,
sample index and identity, then accepts up to eight non-overlapping windows.
The caller reserves one entry per complete window. This costs linear scratch
space and a sort of the passing offsets, but only one pass of correlations.
The input size cap bounds that storage.
