import { CompileErrors } from './CompileErrors'
import { InspectorPanel } from './InspectorPanel'
import { Braces, SlidersHorizontal, Trash2, X } from 'lucide-react'
import type { TypstElement } from '../types'
import { TypstCodeEditor, type EditorSessions } from './TypstCodeEditor'
import { Popover } from './Popover'
import { DEFAULT_TYPST_TOP_INSET } from '../typst/source'

type Props = {
  element: TypstElement
  prelude?: string
  documentKey: string
  sessions: EditorSessions
  onSourceChange: (source: string) => void
  onTopInsetChange: (topInset: number) => void
  onPageFillChange: (pageFill: string) => void
  onDocumentStyles: () => void
  onDelete: () => void
  onClose: () => void
  focusRequest?: number
}

export function TypstInspector({ element, prelude = '', documentKey, sessions, onSourceChange, onTopInsetChange, onPageFillChange, onDocumentStyles, onDelete, onClose, focusRequest }: Props) {
  return (
    <InspectorPanel label="Text box editor">
      <TypstCodeEditor
        key={documentKey}
        documentKey={documentKey}
        sessions={sessions}
        label="Text & Typst source"
        title="Text box"
        value={element.source}
        error={element.error}
        languageContext={{ prelude, width: element.width, height: element.height, topInset: element.topInset, pageFill: element.pageFill }}
        onChange={onSourceChange}
        placeholder="Write text or Typst markup…"
        focusRequest={focusRequest}
        actions={<>
          <Popover label="Box options" icon={<SlidersHorizontal size={15} />}>
            <label className="popover-field" title="Padding above the first line. Increase it if tall fractions or accents are clipped.">Top inset
              <span className="style-number-input"><input type="number" min="0" max="200" step="1" aria-label="Top inset"
                value={element.topInset ?? DEFAULT_TYPST_TOP_INSET}
                onChange={(event) => {
                  const value = Number(event.target.value)
                  if (Number.isFinite(value)) onTopInsetChange(Math.min(200, Math.max(0, value)))
                }} /> pt</span>
            </label>
            <label className="popover-field">Fill (Typst)
              <input className="typst-fill-input" type="text" value={element.pageFill ?? ''} placeholder="Inherit"
                spellCheck={false} onChange={(event) => onPageFillChange(event.target.value)} />
            </label>
            <p className="popover-meta">{Math.round(element.width)} × {Math.round(element.height)} pt</p>
            <div className="popover-actions">
              <button type="button" className="popover-action" onClick={onDocumentStyles}><Braces size={14} /> Edit document styles</button>
              <button type="button" className="popover-action is-danger" onClick={onDelete}><Trash2 size={14} /> Delete text box</button>
            </div>
          </Popover>
          <button className="icon-button" onClick={onClose} title="Close editor" aria-label="Close editor"><X size={16} /></button>
        </>}
      />
      <CompileErrors key={`errors:${documentKey}`} error={element.error} />
    </InspectorPanel>
  )
}
