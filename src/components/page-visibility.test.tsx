import { act, cleanup, render, screen } from '@testing-library/react'
import type { ComponentProps, ReactNode } from 'react'
import type { PDFDocumentProxy } from 'pdfjs-dist'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { CanvasPage } from './CanvasPage'
import { PageThumbnail } from './PageThumbnail'
import { renderPdfPage } from '../lib/pdf'
import type { EditorPage } from '../types'

vi.mock('react-konva', () => ({
  Stage: ({ children }: { children: ReactNode }) => <div data-testid="stage">{children}</div>,
  Layer: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  Group: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  Rect: () => null, Transformer: () => null, Text: () => null,
  Circle: () => null, Image: () => null, Line: () => null,
}))
vi.mock('../lib/pdf', () => ({ renderPdfPage: vi.fn(async () => undefined) }))
let observers: Observer[]
class Observer {
  callback: (entries: { isIntersecting: boolean }[]) => void
  disconnect = vi.fn()
  observe = vi.fn()
  constructor(callback: Observer['callback']) { this.callback = callback; observers.push(this) }
  enter(near: boolean) { act(() => this.callback([{ isIntersecting: near }])) }
}
const page: EditorPage = { id: 'page', sourceIndex: 0, width: 612, height: 792, elements: [] }
const pdf = {} as PDFDocumentProxy
function props(): ComponentProps<typeof CanvasPage> {
  return { page, pageNumber: 1, pdf, zoom: 1, tool: 'select', selection: null,
    penColor: 'black', penRadius: 2, eraserRadius: 10, onActivate: vi.fn(), onSelect: vi.fn(),
    onChangeElement: vi.fn(), onResizeEnd: vi.fn(), onDropElement: vi.fn(), onDragPreview: vi.fn(),
    onAddStroke: vi.fn(), onEraseAt: vi.fn(), onCreateTypst: vi.fn() }
}
beforeEach(() => { observers = []; vi.stubGlobal('IntersectionObserver', Observer); vi.clearAllMocks() })
afterEach(() => { cleanup(); vi.unstubAllGlobals(); vi.restoreAllMocks() })
const settle = async () => { await act(async () => { await Promise.resolve() }) }

it('defers offscreen canvas work, retains geometry, and reuses the raster when returning', async () => {
  const initial = props()
  const { container, rerender, unmount } = render(<CanvasPage {...initial} />)
  expect(container.querySelector('.page-shell')).toHaveStyle({ width: '612px', height: '792px' })
  expect(screen.queryByTestId('stage')).not.toBeInTheDocument()
  expect(renderPdfPage).not.toHaveBeenCalled()
  observers[0].enter(true)
  await settle()
  expect(screen.getByTestId('stage')).toBeInTheDocument()
  expect(renderPdfPage).toHaveBeenCalledTimes(1)
  observers[0].enter(false)
  expect(screen.queryByTestId('stage')).not.toBeInTheDocument()
  observers[0].enter(true)
  await settle()
  expect(renderPdfPage).toHaveBeenCalledTimes(1)
  observers[0].enter(false)
  rerender(<CanvasPage {...initial} zoom={2} />)
  expect(renderPdfPage).toHaveBeenCalledTimes(1)
  observers[0].enter(true)
  await settle()
  expect(renderPdfPage).toHaveBeenCalledTimes(2)
  expect(renderPdfPage).toHaveBeenLastCalledWith(pdf, 1, expect.any(HTMLCanvasElement), 2, expect.any(AbortSignal))
  unmount()
  expect(observers[0].disconnect).toHaveBeenCalledOnce()
})

it('defers thumbnail PDFs and overlays and reuses completed thumbnail rasters', async () => {
  const edited = { ...page, elements: [{ id: 'image', kind: 'image' as const, x: 0, y: 0, width: 10, height: 10,
    dataUrl: 'data:image/png;base64,AA==', mime: 'image/png' as const, naturalWidth: 10, naturalHeight: 10 }] }
  const { container } = render(<PageThumbnail page={edited} pdf={pdf} />)
  expect(renderPdfPage).not.toHaveBeenCalled()
  expect(container.querySelector('img')).toBeNull()
  observers[0].enter(true)
  await settle()
  expect(renderPdfPage).toHaveBeenCalledTimes(1)
  expect(container.querySelector('img')).not.toBeNull()
  observers[0].enter(false)
  observers[0].enter(true)
  await settle()
  expect(renderPdfPage).toHaveBeenCalledTimes(1)
})

it('cancels a PDF draw when it leaves the viewport and pauses artwork in hidden tabs', async () => {
  const { rerender } = render(<CanvasPage {...props()} />)
  observers[0].enter(true)
  const signal = vi.mocked(renderPdfPage).mock.calls[0][4]!
  observers[0].enter(false)
  expect(signal.aborted).toBe(true)
  // Selection keeps the stage available for cross-page drags, even offscreen.
  rerender(<CanvasPage {...props()} selection={{ pageId: 'page', elementId: 'selected' }} />)
  expect(screen.getByTestId('stage')).toBeInTheDocument()
  const visibility = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden')
  act(() => document.dispatchEvent(new Event('visibilitychange')))
  expect(screen.queryByTestId('stage')).not.toBeInTheDocument()
  visibility.mockReturnValue('visible')
  act(() => document.dispatchEvent(new Event('visibilitychange')))
  expect(screen.getByTestId('stage')).toBeInTheDocument()
})
