import { CompileErrors } from './CompileErrors'
import { InspectorPanel } from './InspectorPanel'
import { X } from 'lucide-react'
import { setSharedFontSize, sharedFontSize } from '../lib/shared-styles'
import { TypstCodeEditor, type EditorSessions } from './TypstCodeEditor'

type Props = {
  source: string
  documentKey: string
  sessions: EditorSessions
  error?: string
  onChange: (source: string) => void
  onClose: () => void
}

export function PreludeInspector({ source, documentKey, sessions, error, onChange, onClose }: Props) {
  return (
    <InspectorPanel label="Document styles editor">
      <TypstCodeEditor
        key={documentKey}
        documentKey={documentKey}
        sessions={sessions}
        label="Shared styles source"
        title="Document styles"
        value={source}
        error={error}
        languageContext={{ section: 'prelude' }}
        onChange={onChange}
        placeholder={'#set text(font: "New Computer Modern", size: 10pt)\n\n#let note(body) = block(\n  inset: 8pt,\n  fill: luma(95%),\n  body,\n)'}
        actions={<button className="icon-button" onClick={onClose} title="Close document styles" aria-label="Close document styles"><X size={16} /></button>}
      />
      <div className="document-style-controls">
        <label title="Sets the shared font size. Individual text boxes can override it.">Font size
          <span className="style-number-input"><input type="number" min="1" max="200" step="0.5" aria-label="Font size for all text boxes"
            value={sharedFontSize(source) ?? (source.trim() ? '' : 12)} placeholder="—"
            onChange={(event) => { if (event.target.value) onChange(setSharedFontSize(source, Number(event.target.value))) }} /> pt</span>
        </label>
      </div>
      <CompileErrors key={`errors:${documentKey}`} error={error} />
    </InspectorPanel>
  )
}
