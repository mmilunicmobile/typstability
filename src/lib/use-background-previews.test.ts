import { act, cleanup, renderHook } from '@testing-library/react'
import { useCallback, useState } from 'react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { EditorDocument } from '../types'
import { useBackgroundPreviews } from './use-background-previews'
import { compileTypstSvg } from '../typst/client'

vi.mock('../typst/client', () => ({ compileTypstSvg: vi.fn(async () => '<svg/>') }))
const initial = (): EditorDocument => ({ name: 'Test', originalPdf: null, updatedAt: 1, prelude: '', pages: [
  { id: 'page', sourceIndex: null, width: 612, height: 792, elements: [
    { id: 'text', kind: 'typst', x: 0, y: 0, width: 100, height: 50, source: 'hello' },
  ] },
] })
function useHarness({ epoch = 1, enabled = true } = {}) {
  const [document, setDocument] = useState(initial)
  const update = useCallback((updater: (doc: EditorDocument) => EditorDocument) => setDocument(updater), [])
  useBackgroundPreviews(document, undefined, undefined, epoch, enabled, update)
  return { document, setDocument }
}
beforeEach(() => { vi.useFakeTimers(); vi.mocked(compileTypstSvg).mockReset().mockResolvedValue('<svg/>') })
afterEach(() => { cleanup(); vi.useRealTimers() })
const advance = async (ms: number) => { await act(async () => { await vi.advanceTimersByTimeAsync(ms) }) }

it('coalesces a burst of shared styles into one compile and remains idle after completion', async () => {
  const { result } = renderHook(() => useHarness())
  for (let i = 0; i < 10; i++) {
    act(() => result.current.setDocument((doc) => ({ ...doc, prelude: `#set text(size: ${i + 10}pt)` })))
    await advance(50)
  }
  expect(compileTypstSvg).not.toHaveBeenCalled()
  await advance(150)
  expect(compileTypstSvg).toHaveBeenCalledTimes(1)
  expect(compileTypstSvg).toHaveBeenLastCalledWith('hello', 100, 50, '#set text(size: 19pt)', '', expect.anything())
  expect(result.current.document.pages[0].elements[0]).toMatchObject({ previewSvg: '<svg/>', previewPrelude: '#set text(size: 19pt)' })
  await advance(60_000)
  expect(compileTypstSvg).toHaveBeenCalledTimes(1)
})

it('cancels stale in-flight work on edits, project changes and library navigation', async () => {
  const pending: { resolve: (svg: string) => void; signal: AbortSignal }[] = []
  vi.mocked(compileTypstSvg).mockImplementation((_s, _w, _h, _p, _f, options) => new Promise((resolve) => {
    pending.push({ resolve, signal: options!.signal! })
  }))
  const { result, rerender } = renderHook(useHarness, { initialProps: { epoch: 1, enabled: true } })
  await advance(150)
  act(() => result.current.setDocument((doc) => ({ ...doc, prelude: 'new' })))
  expect(pending[0].signal.aborted).toBe(true)
  await advance(150)
  rerender({ epoch: 2, enabled: true })
  expect(pending[1].signal.aborted).toBe(true)
  await advance(150)
  rerender({ epoch: 2, enabled: false })
  expect(pending[2].signal.aborted).toBe(true)
  await act(async () => pending.forEach(({ resolve }) => resolve('stale')))
  expect(result.current.document.pages[0].elements[0]).not.toHaveProperty('previewSvg')
})

it('reports a failed preview once, and retries when its input changes', async () => {
  vi.mocked(compileTypstSvg).mockRejectedValue(new Error('invalid Typst'))
  const { result } = renderHook(() => useHarness())
  await advance(150)
  expect(result.current.document.pages[0].elements[0]).toMatchObject({ error: 'invalid Typst' })
  await advance(60_000)
  expect(compileTypstSvg).toHaveBeenCalledTimes(1)
  vi.mocked(compileTypstSvg).mockResolvedValue('<svg/>')
  act(() => result.current.setDocument((doc) => ({ ...doc, prelude: 'fixed' })))
  await advance(150)
  expect(result.current.document.pages[0].elements[0]).toMatchObject({ previewSvg: '<svg/>', error: undefined })
})
