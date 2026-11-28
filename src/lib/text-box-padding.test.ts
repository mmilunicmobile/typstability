import { describe, expect, it } from 'vitest'
import type { EditorDocument, TypstElement } from '../types'
import { migrateTextBoxPadding } from './text-box-padding'
import { parseProject, serializeProject } from './project-file'

function document(element: Partial<TypstElement> = {}): EditorDocument {
  return { name: 'Legacy', prelude: '', originalPdf: null, updatedAt: 1, defaultTopInset: 9,
    pages: [{ id: 'page', sourceIndex: null, width: 612, height: 792, elements: [
      { id: 'box', kind: 'typst', x: 10, y: 30, width: 100, height: 50, source: '$hat(x)$', ...element },
    ] }] }
}
function box(doc: EditorDocument) { return doc.pages[0].elements[0] as TypstElement }

describe('legacy text box padding', () => {
  it.each([[12, 10], [4, 2], [2, 0], [0, -2]])('preserves a %spt inset accounting for built-in padding', (topInset, spacer) => {
    const old = document({ topInset, previewSvg: 'old' })
    const result = box(migrateTextBoxPadding(old))
    expect(result.source).toBe(spacer === 0 ? '$hat(x)$' : `#v(${spacer}pt, weak: false)\n$hat(x)$`)
    expect(result).toMatchObject({ x: 10, y: 30, width: 100, height: 50, paddingVersion: 1 })
    expect(result.topInset).toBeUndefined()
    expect(result.previewSvg).toBeUndefined()
    expect(box(old).topInset).toBe(topInset)
  })

  it('uses the historical 4pt fallback, not the default for newly created boxes', () => {
    expect(box(migrateTextBoxPadding(document())).source).toBe('#v(2pt, weak: false)\n$hat(x)$')
  })

  it('preserves the capped inset of a tiny legacy box', () => {
    expect(box(migrateTextBoxPadding(document({ topInset: 20, height: 0.2 }))).source)
      .toBe('#v(-1.9pt, weak: false)\n$hat(x)$')
  })

  it('recognizes the previous automatic-headroom preview and keeps its zero padding', () => {
    expect(box(migrateTextBoxPadding(document({ previewHeadroom: 20 }))).source)
      .toBe('#v(-2pt, weak: false)\n$hat(x)$')
  })

  it('does not change current boxes or migrate twice after project round trips', () => {
    const migrated = migrateTextBoxPadding(document({ topInset: 12 }))
    const reopened = migrateTextBoxPadding(parseProject(serializeProject(migrated)))
    expect(box(reopened).source).toBe(box(migrated).source)
    expect(box(migrateTextBoxPadding(document({ paddingVersion: 1 }))).source).toBe('$hat(x)$')
  })
})
