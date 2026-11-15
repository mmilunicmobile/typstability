# Typstability for macOS

> [!WARNING]
> The native app is close to an MVP and still has plenty of bugs. Treat this as an early preview and keep backups of projects you care about.

Typstability for macOS uses AppKit and SwiftUI for the canvas and project library. The source editor uses [CodeEditSourceEditor](https://github.com/CodeEditApp/CodeEditSourceEditor) with highlights supplied by Typst's parser. The app links the Rust Typst compiler, Typstyle formatter, and editable PDF engine directly. PDFKit draws original pages and compiled previews. Tinymist communicates over standard I/O.

## Build and open

Use macOS 14 or later, the Xcode Command Line Tools, and Rust 1.92 or later. The build uses the architecture of the Mac running it.

```sh
./native/build.sh
open native/build/Typstability.app
```

The first build downloads the public Rust and Swift dependencies. The build creates an ad hoc signed app for local use. Drag the built app into Applications if you want to install it there. The macOS build does not need Node.js.

To include a [Tinymist executable](https://github.com/Myriad-Dreamin/tinymist/releases) in the app, build with:

```sh
./native/build.sh --tinymist /absolute/path/to/tinymist
```

The app can also use an installed Tinymist. In the Typst source inspector, click the lightning icon and select **Connect** or **Choose Tinymist…**. When connected, **Control–Space** requests completion. Enable **Show Typst Completions While Typing** in Settings if you want automatic suggestions. Hover a symbol for documentation. Inline compiler diagnostics and **Format Typst** (**Shift–Option–F**) work independently of Tinymist. Press **Command–F** for find and replace. Use the source editor’s gutter to fold indented blocks.

## Projects and PDF editing

- Start a blank project, open a PDF, or import an editable `.typstability` project. To move a project from the web app, export it there as an editable project and open the file in the macOS app.
- Select **Text** and drag on the page to make a Typst box. Select a box or image to move or resize it. Drag to another page to move it there. Shift keeps resize proportions and Option temporarily disables snapping. With the canvas focused, arrow keys nudge by 1 pt and Shift–arrow nudges by 10 pt. Press Return or double-click a text box to focus its source.
- Use the page rail to jump between pages and reorder them by dragging. Pinch over the canvas to zoom. Use the zoom menu for Fit Width or a fixed percentage.
- Add images from the Insert menu, the clipboard, or Finder. Edit the crop in the inspector. The image’s original pixels stay in the project. Draw and erase strokes with the canvas tools.
- Open Document Styles in the toolbar to edit the shared Typst prelude and default text-box padding. Set the app appearance and editor theme in **Typstability → Settings**.
- **Export PDF** creates a PDF with printable annotations and editable Typstability data. **Export Editable Project** saves a transferable project backup. Both formats work with the web editor.

The app autosaves to `~/Library/Application Support/Typstability/Projects`. Open the project library to rename, duplicate, or delete a project.

## Agent access

Open a project and enable **Agent Access** from the status bar. Copy the command shown there, then configure your MCP client to run the app executable with `--mcp` and the displayed socket path. The transport is local stdio to a per-session Unix socket. The two tools, `typstability_read_session` and `typstability_edit_session`, use the same revision checking and edit operations as the browser app. Disable access or return to the project library to close the connection.

## Live preview

The preview worker prioritizes the active text box, then visible page content and thumbnails. It keeps only the newest queued edit for a box. Typst retains parsed sources for the 64 most recently compiled boxes and reuses unchanged syntax and memoized layout across edits. An incomplete edit leaves the last successful preview visible while the inspector shows current diagnostics.

Small previews render directly into native pixel buffers. Larger previews use vector artwork so they stay sharp when zoomed. PDF exports use vector artwork for every text box.

In an optimized Apple Silicon build, a warmed replay of 40 edits to a dense 480 × 920 pt box, spaced 65 ms apart, rendered all 40 previews at Retina scale. The 95th percentile was about 10 ms across three runs, including the queue, compilation, and offscreen drawing. The previous preview queue rendered only the last edit, 191–199 ms after the last input.

## Tests

```sh
cargo test --locked --manifest-path native/engine/Cargo.toml
./native/test-preview-queue.sh
```

Battery use still needs measurement.
