# Verification

iPad Pro 11-inch (M5) simulator with a real 38-page lecture PDF. 50 automated tests pass. The Release build for iPad hardware succeeds (unsigned). The test-only key and server overrides are absent from that binary.

**Answers came from a local stand-in, not from Gemini** (`Tools/stub_server.py`), which records what the app sends. No API key was available. **No physical iPad or Apple Pencil was used**; strokes and lassos were injected touches.

| Check | Result |
|---|---|
| Printed paragraph | Sent sharp, print only |
| Small equation | 2575×307 px, subscripts and primes crisp |
| Same circle at fit, about 6× zoom partly off screen, and in a follow-up | Byte-identical image (`ba4596123145794c`) |
| Diagram with handwriting | Small 0.5 and 0.4 labels legible |
| Handwriting and highlight over print, concave outline | All three visible; white outside the outline |
| Mask tests with clipping switched off | Both fail, as they should |
| Typed question, Explain this, follow-up, asking again with the panel open | Work; outline stays visible |
| Move, duplicate, restyle, resize, delete on a lasso | Work |
| Rate limit, dropped connection, no key | Clear message and Try again; with no key nothing is sent |
| Added region from another page | Sent as its own image |
| Saved answer after relaunch | Pin and list restored; the next follow-up resent both images unchanged |
| Cards from an answer and from a lasso; review, grading, badges | Work |
| Search | Finds printed text, jumps and flashes the word; also finds saved answers |
| Export | 38 pages, selectable text, ink and highlight present; the source PDF's checksum is unchanged |
| Portrait with the panel open | Fits; the long selection bar scrolls |

Problems found and fixed while verifying: a crash on undo, the keyboard covering the selection or search field, a selection wider than the remaining canvas, a card showing the wrong region's picture, and a test server that recorded the first image's hash for every image. That last one was rechecked with the corrected server. The earlier results above involve single-image conversations, so it did not affect them.

One pinch made quickly was ignored once, and later pinches worked. The cause was not found.

## Gemini

The app was first checked with a different provider's request format. After the switch to `gemini-3.8-flash`, these were rerun:

- Explain this and a follow-up in the simulator. The image was byte-identical to the one sent before the switch, and the thought signature went back unchanged.
- The no-key screen.
- All automated tests, with new ones for Gemini's endings and errors: cut off at the length limit, failed, empty, blocked, overloaded, over 20 MB.

Google's live service was called only with no key and with a made-up key. Its docs say a bad key returns 401, but it returned 400 with `API_KEY_INVALID`; the app handles both. A real answer, including whether the model accepts `resolution: ultra_high` as documented, is still to be confirmed with a real key.

## Rerun
Run the tests with Product > Test in Xcode. To see what the app sends, start `python3 Tools/stub_server.py verification/raw 8787`, then launch a Debug build with `MARGIN_TEST_KEY=test` and `MARGIN_TEST_BASE_URL=http://localhost:8787`.
