// Extra artwork above the logical box; consumers offset it upward by this amount.
export const TYPST_TOP_HEADROOM = 18
// Padding inside the selection, painted with the box background.
export const TYPST_TOP_PADDING = 2

export type SourceSection = 'source' | 'prelude'
export type WrappedSource = {
  text: string
  source: { from: number; to: number }
  prelude: { from: number; to: number }
}

// The compiler and language server must see exactly the same wrapper. Keep
// offsets beside its construction so multiline shared styles cannot drift.
export function mapSource(
  source: string,
  prelude: string,
  width: number,
  height: number,
  pageFill = '',
): WrappedSource {
  const head = '#set text(font: "New Computer Modern", size: 12pt)\n#set page(fill: white)\n'
  // Capture the inherited or per-box fill before making the page transparent.
  // Paint only the logical box, leaving headroom available for overflowing ink.
  const middle = `
${pageFill.trim() ? `#set page(fill: ${pageFill.trim()})` : ''}
#show: body => context {
  let box-fill = page.fill
  set page(width: ${width}pt, height: ${height + TYPST_TOP_HEADROOM}pt, margin: 0pt, fill: none,
    background: place(top + left, dy: ${TYPST_TOP_HEADROOM}pt,
      rect(width: ${width}pt, height: ${height}pt, fill: if box-fill == auto { white } else { box-fill }, stroke: none)))
  body
}
#block(width: 100%, height: 100%, clip: true)[
#v(${TYPST_TOP_HEADROOM + TYPST_TOP_PADDING}pt, weak: false)
`
  const preludeFrom = head.length
  const sourceFrom = preludeFrom + prelude.length + middle.length
  return {
    text: head + prelude + middle + source + '\n]',
    prelude: { from: preludeFrom, to: preludeFrom + prelude.length },
    source: { from: sourceFrom, to: sourceFrom + source.length },
  }
}

export function wrapSource(...args: Parameters<typeof mapSource>) {
  return mapSource(...args).text
}
