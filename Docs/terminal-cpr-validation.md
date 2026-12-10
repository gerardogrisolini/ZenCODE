# Independent CPR / native-history validation

This guide records the CPR (cursor position report) protocol of the terminal
layout and the limits that remain to review. No automated test covers it: a
synthetic VT model is not evidence that a real terminal's native history/reflow
behavior has passed, so check these points on a real terminal.

## Protocol and remaining limits to review

CPR has no request ID. A session permits one in-flight query. Timeout/cancellation
fences future queries; one late numeric `CSI row;column R` is drained, then such
sequences again belong to ordinary key parsing (including modified F3). While a
report is outstanding, a key with exactly that wire representation is inherently
indistinguishable from CPR. Arming is refused without changing input state when
any ESC/CSI prefix is already buffered, including an opening paste delimiter.
Only a report prefix already present at timeout/cancellation gets a 750 ms grace
period; an unfinished prefix is then released without dropping bytes. Newly
pressed Escape/partial CSI follows ordinary raw-reader polling, even while one
late complete report is expected. Test both cases.

The query waits 2.5 s for a reply. There is never a new query after a timeout
without a reply, nor after a rejection or cancellation: the fence holds for the
rest of the session. The only new query allowed follows a reply already read
for a query that a later physical resize superseded. That reply is discarded,
because it describes an intermediate geometry, and exactly one query is then
issued for the committed geometry. Several resizes before the commit still
produce only one new query. If that query cannot be armed, the layout falls back
to append-only, as for any refused query.

The writer retains only the unfinished paragraph to compute continuation and
repair its last grapheme, not to replay transcript. Escape buffering is bounded.
Actual Unicode widths still depend on the terminal/font; especially exercise
wide glyphs at the last cell, variation selectors, ZWJ and CR overwrite.
The fallback preserves unknown chrome rather than erasing guessed coordinates.
It resets DECOM/margins, uses `CUP 999999;1` clamped by the emulator to the current
physical bottom, then allocates a fresh line with CRLF; no stale height is used.
Verify this clamp on the real emulator with a tall and narrow resize.
Shutdown/restart also drains pending chunks without erasure when resize ownership
is stale, even before the debounced query was armed. Obsolete chrome can remain
in native history. No ED3/RIS/history cleanup is
allowed. Direct uncoordinated binary/TTY writes are outside the compositor's
ownership contract and must not be introduced.
