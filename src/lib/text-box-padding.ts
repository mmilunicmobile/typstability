import type { EditorDocument } from '../types'
import { TYPST_TOP_PADDING } from '../typst/source'

export const TEXT_BOX_PADDING_VERSION = 1

/** Turn the old inset into editable source once, preserving its effective offset. */
export function migrateTextBoxPadding(document: EditorDocument): EditorDocument {
  return { ...document, pages: document.pages.map((page) => ({ ...page,
    elements: page.elements.map((element) => {
      if (element.kind !== 'typst' || element.paddingVersion === TEXT_BOX_PADDING_VERSION) return element
      // Boxes from the first automatic-headroom release have no inset. Older
      // selector-based boxes used 4pt when no explicit value was stored.
      const oldInset = element.topInset ?? (element.previewHeadroom === undefined ? 4 : 0)
      const inset = Math.min(Math.max(0, oldInset), Math.max(0, element.height - Math.min(1, element.height / 2)))
      const padding = inset - TYPST_TOP_PADDING
      const migrated = { ...element, paddingVersion: TEXT_BOX_PADDING_VERSION,
        source: padding === 0 ? element.source : `#v(${padding}pt, weak: false)\n${element.source}`,
        previewSvg: undefined,
      }
      delete migrated.topInset
      return migrated
    }),
  })) }
}
