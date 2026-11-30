import { act, cleanup, renderHook } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { FIT_SETTLE_MS, PREVIEW_PROPERTY, useViewportZoom } from './use-viewport-zoom'

afterEach(() => { cleanup(); vi.unstubAllGlobals() })

it('allows manual overflow, then fits on the next drag and restores the preference as space returns', () => {
  let resized!: () => void
  const disconnect = vi.fn()
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback: () => void) { resized = callback }
    observe() {}
    disconnect = disconnect
  })
  let width = 900
  const viewport = document.createElement('main')
  viewport.getBoundingClientRect = () => ({ width }) as DOMRect
  Object.defineProperty(viewport, 'clientWidth', { get: () => width })
  const ref = { current: viewport }
  const hook = renderHook(() => useViewportZoom(ref, 612, true))
  expect(hook.result.current.zoom).toBe(0.9)
  act(() => { width = 400; resized() })
  expect(hook.result.current.zoom).toBeCloseTo(352 / 612)
  act(() => hook.result.current.setZoom(1.2))
  expect(hook.result.current.zoom).toBe(1.2)
  // A content-induced observer notification must not undo a manual override.
  act(() => resized())
  expect(hook.result.current.zoom).toBe(1.2)
  act(() => { width = 380; resized() })
  expect(hook.result.current.zoom).toBeCloseTo(332 / 612)
  act(() => { width = 1000; resized() })
  expect(hook.result.current.zoom).toBe(1.2)
  hook.unmount()
  expect(disconnect).toHaveBeenCalled()
})

it('keeps the same point on a later page visible when the inspector opens, resizes and closes', () => {
  let resized!: () => void
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback: () => void) { resized = callback }
    observe() {}
    disconnect() {}
  })
  let width = 900
  const viewport = document.createElement('main')
  viewport.style.scrollBehavior = 'smooth'
  viewport.getBoundingClientRect = () => ({ width, top: 100 }) as DOMRect
  Object.defineProperties(viewport, {
    clientWidth: { get: () => width },
    clientHeight: { value: 600 },
  })
  const pages = Array.from({ length: 5 }, () => {
    const page = document.createElement('section')
    page.className = 'page-shell'
    viewport.append(page)
    return page
  })
  const ref = { current: viewport }
  const hook = renderHook(() => {
    const result = useViewportZoom(ref, 612, true)
    // Model the page layout committed by CanvasPage, including fixed margins.
    pages.forEach((page, index) => {
      page.getBoundingClientRect = () => {
        const top = 100 + 36 + index * (792 * result.zoom + 80) - viewport.scrollTop
        return { top, bottom: top + 792 * result.zoom } as DOMRect
      }
    })
    return result
  })
  const thirdPagePoint = 180
  viewport.scrollTop = 36 + 2 * (792 * 0.9 + 80) + thirdPagePoint * 0.9
  const pointY = () => pages[2].getBoundingClientRect().top + thirdPagePoint * hook.result.current.zoom
  expect(pointY()).toBeCloseTo(100)

  for (const nextWidth of [540, 420, 900]) {
    act(() => { width = nextWidth; resized() })
    expect(hook.result.current.zoom).toBeCloseTo(Math.min(0.9, (width - 48) / 612))
    expect(pointY()).toBeCloseTo(100)
    expect(viewport.style.scrollBehavior).toBe('smooth')
  }

  // Focusing another box without a width change must leave scrolling alone.
  const scrollTop = viewport.scrollTop
  act(() => resized())
  expect(viewport.scrollTop).toBe(scrollTop)
})

describe('workspace lifecycle', () => {
  it('observes after opening a project and refits for wider pages', () => {
    vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
    const viewport = document.createElement('main')
    viewport.getBoundingClientRect = () => ({ width: 600 }) as DOMRect
    Object.defineProperty(viewport, 'clientWidth', { value: 600 })
    const ref = { current: viewport }
    const hook = renderHook(({ enabled, width }) => useViewportZoom(ref, width, enabled), { initialProps: { enabled: false, width: 612 } })
    hook.rerender({ enabled: true, width: 612 })
    expect(hook.result.current.zoom).toBe(0.9)
    hook.rerender({ enabled: true, width: 1000 })
    expect(hook.result.current.zoom).toBeCloseTo(0.552)
  })
})

describe('live resizing', () => {
  it('previews a refit with CSS scaling and commits once the viewport settles', () => {
    vi.useFakeTimers()
    let resized!: () => void
    vi.stubGlobal('ResizeObserver', class {
      constructor(callback: () => void) { resized = callback }
      observe() {}
      disconnect() {}
    })
    let width = 600
    const viewport = document.createElement('main')
    viewport.getBoundingClientRect = () => ({ width }) as DOMRect
    Object.defineProperty(viewport, 'clientWidth', { get: () => width })
    const content = document.createElement('div')
    const viewportRef = { current: viewport }
    const contentRef = { current: content }
    const hook = renderHook(() => useViewportZoom(viewportRef, 612, true, contentRef))
    const initial = hook.result.current.zoom
    expect(initial).toBeCloseTo(552 / 612)
    act(() => { width = 500; resized() })
    act(() => { width = 400; resized() })
    expect(hook.result.current.zoom).toBe(initial)
    expect(Number(content.style.getPropertyValue(PREVIEW_PROPERTY))).toBeCloseTo((352 / 612) / initial)
    act(() => { vi.advanceTimersByTime(FIT_SETTLE_MS) })
    expect(hook.result.current.zoom).toBeCloseTo(352 / 612)
    expect(content.style.getPropertyValue(PREVIEW_PROPERTY)).toBe('')
    // A manual zoom cancels a pending refit.
    act(() => { width = 300; resized() })
    act(() => hook.result.current.setZoom(1.5))
    act(() => { vi.advanceTimersByTime(FIT_SETTLE_MS) })
    expect(hook.result.current.zoom).toBe(1.5)
    expect(content.style.getPropertyValue(PREVIEW_PROPERTY)).toBe('')
    vi.useRealTimers()
  })
})
