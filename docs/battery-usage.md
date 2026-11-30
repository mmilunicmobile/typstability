# Battery usage analysis (issue #26)

The code audit found avoidable compilation and rasterization work during editing,
zooming and navigation. It did not find a continuous application polling or
animation loop while idle. The improvements below remove redundant work without
lowering PDF resolution, changing Typst output, or slowing the selected box's
existing live-preview cadence.

## Findings and changes

| Work source | Previous behavior | Change |
| --- | --- | --- |
| Typst worker startup | A worker was created as soon as the client module loaded, including on the project library screen. WASM initialization itself was already lazy. | Create the worker on the first compile request. |
| Duplicate previews | Each request compiled, even when the same box was reselected or identical boxes requested the same artwork. | Share in-flight requests and cache successful SVGs by source, dimensions, shared styles and fill. Retain at most 32 previews and 2 million combined key/SVG characters. PDF bytes are never cached. |
| Superseded previews | Every posted request entered the worker's serial queue. Ignoring its result did not avoid compilation. | Keep the queue on the client, send only one request at a time, and remove cancelled jobs before sending them. Cancelling one caller does not cancel other callers sharing its request. Interactive previews and PDF exports run ahead of queued background jobs. |
| Shared-style edits | Every keystroke immediately requested a compile for every unselected text box. | Debounce each background box by 150 ms, cancel obsolete queued requests, and guard against results from a previous project. Failed inputs remain idle until changed. |
| PDF pages | Every document page and rail thumbnail rasterized on opening; all document PDFs rerasterized on zoom. | Render within 300 CSS pixels of each scrollport. Cancel draws that leave this region and defer zoom redraws for distant pages. Reuse completed rasters when returning at the same dimensions and pixel ratio. |
| Canvas overlays | Every page kept a Konva stage, backing buffers and object tree mounted. | Keep full page geometry for scrolling, navigation and drop targets, but mount stages near the viewport. Preserve the selected page and active drawing gestures while visible. Defer thumbnail overlays too. |
| Hidden tabs | Preview work continued after switching away. | Cancel queued previews and PDF draws while hidden, unmount artwork, and regenerate/reuse the current result when visible again. Autosave and export are independent and continue to work. |
| Selection transformer | Reattached its nodes and requested a draw after every object render. | Reattach only when selection or dimensions change. |

The existing incremental Typst compiler and renderer remain alive between requests
so their syntax, font and layout caches are preserved. An already-running WASM
compile finishes: interrupting it would require terminating the worker and losing
those caches. Its obsolete result is discarded, and subsequent cancelled work
never reaches the worker. Export jobs are retained even if the tab becomes hidden.

## Verification

Automated regression tests measure work counts rather than estimated battery
percentages:

- Two simultaneous identical preview requests plus a repeat use one worker request.
- With a worker blocked by one compile, 100 subsequently cancelled edits send zero
  requests; only the active job, final interactive job, PDF export and surviving
  background job run. Export remains ahead of background work.
- Ten shared-style changes 50 ms apart produce one background compile for the final
  input. Advancing another simulated minute produces no further work.
- Invalid input does not retry continuously. Changing it retries and clears the error.
- Superseded input, project changes, library navigation and unmount cancel pending work.
- Offscreen pages/rail thumbnails do not render PDFs or overlays. Returning reuses a
  completed raster; changing zoom while offscreen redraws only on return. Draws are
  cancelled when leaving the region, and hidden tabs release their stages.
- Existing editing, history, alignment, zoom, project persistence and editable-PDF
  round-trip tests continue to pass.

A local browser smoke test created a text box containing an accent and fraction,
compiled it with the real WASM worker, added four pages, navigated away and back,
and exported the five-page PDF successfully. Five page shells stayed mounted,
with only two Konva stages near the viewport. The text preview recovered after
navigation, and the browser reported no console errors.

Validation: ESLint, 154 tests across 35 files, TypeScript/production build and
`git diff --check` passed. The build retains its existing bundle-size warning.

## Limits and follow-up measurement

These results demonstrate eliminated work, not a measured reduction in watts or
battery drain. Actual savings depend on document size, hardware, browser, zoom,
shared-style edits and time spent scrolling. A hardware comparison should use the
same document, browser, display brightness and power mode on the base and fixed
versions: record idle time, rapid typing, shared-style changes, repeated zoom and
long-document navigation separately, including a hidden-tab interval. Compare CPU
time, energy impact, worker activity and memory after warm-up.

Visible PDF rendering retains native device-pixel-ratio resolution. Very high zoom
therefore remains expensive; reducing it would trade away visual quality. Visited
PDF canvases retain their latest raster so revisiting does not repeat work. This
uses memory proportional to visited pages. There is no polling added to manage
visibility; IntersectionObserver and visibility-change events drive the updates.
Browsers without IntersectionObserver fall back to eager rendering to preserve
functionality. No new dependencies or external services are required.
