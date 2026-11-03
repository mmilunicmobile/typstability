import { act, cleanup, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useTrackpadZoom } from './use-trackpad-zoom'
import { FIT_SETTLE_MS, PREVIEW_PROPERTY, useViewportZoom } from './use-viewport-zoom'

beforeEach(() => { vi.useFakeTimers() })
afterEach(() => { cleanup(); document.body.replaceChildren(); vi.useRealTimers() })

function setup(enabled = true, withContent = true) {
  const viewport = document.createElement('main')
  const content = document.createElement('div')
  const page = document.createElement('section')
  page.className = 'page-shell'
  page.getBoundingClientRect = () => ({ left: 100, top: 50 }) as DOMRect
  content.append(page)
  viewport.append(content)
  document.body.append(viewport)
  const viewportRef = { current: viewport }
  const contentRef = { current: withContent ? content : null }
  const hook = renderHook(({ active }) => {
    // Fitting is disabled so only gestures change the zoom.
    const zoom = useViewportZoom(viewportRef, 612, false, contentRef)
    useTrackpadZoom(viewportRef, zoom.displayedZoom, zoom.previewZoom, active)
    return zoom
  }, { initialProps: { active: enabled } })
  act(() => hook.result.current.setZoom(1))
  const shown = () => hook.result.current.displayedZoom()
  const wheel = (options: WheelEventInit) => {
    const event = new WheelEvent('wheel', { bubbles: true, cancelable: true, clientX: 200, clientY: 150, ...options })
    act(() => { page.dispatchEvent(event) })
    return event
  }
  const gesture = (type: string, scale = 1) => {
    const event = Object.assign(new Event(type, { bubbles: true, cancelable: true }), { scale, clientX: 200, clientY: 150 })
    act(() => { page.dispatchEvent(event) })
    return event
  }
  return { viewport, content, hook, shown, wheel, gesture }
}

describe('trackpad zoom', () => {
  it('zooms a Ctrl+wheel pinch, preserves its pointer anchor and leaves normal scrolling native', () => {
    const { shown, viewport, wheel } = setup()
    expect(wheel({ deltaY: 20 }).defaultPrevented).toBe(false)
    expect(shown()).toBe(1)
    expect(wheel({ ctrlKey: true, deltaY: -Math.log(1.2) / 0.01 }).defaultPrevented).toBe(true)
    expect(shown()).toBeCloseTo(1.2)
    expect(viewport.scrollLeft).toBeCloseTo(20)
    expect(viewport.scrollTop).toBeCloseTo(20)
  })
  it('accumulates quick pinches and clamps zoom to the supported range', () => {
    const { shown, wheel } = setup()
    wheel({ ctrlKey: true, deltaY: -200 })
    expect(shown()).toBe(5)
    wheel({ ctrlKey: true, deltaY: 200 })
    wheel({ ctrlKey: true, deltaY: 200 })
    expect(shown()).toBe(0.1)
    wheel({ ctrlKey: true, deltaY: 200 })
    expect(shown()).toBe(0.1)
  })
  it('supports Safari gesture scale without double-applying associated wheel events', () => {
    const { shown, gesture, wheel } = setup()
    expect(gesture('gesturestart').defaultPrevented).toBe(true)
    gesture('gesturechange', 1.5)
    expect(shown()).toBe(1.5)
    wheel({ ctrlKey: true, deltaY: -50 })
    expect(shown()).toBe(1.5)
    gesture('gesturechange', 2)
    expect(shown()).toBe(2)
    gesture('gestureend')
    wheel({ ctrlKey: true, deltaY: 10 })
    expect(shown()).toBeLessThan(2)
  })
  it('binds only while a workspace is open and removes listeners on cleanup', () => {
    const { hook, wheel } = setup(false)
    expect(wheel({ ctrlKey: true, deltaY: -10 }).defaultPrevented).toBe(false)
    hook.rerender({ active: true })
    expect(wheel({ ctrlKey: true, deltaY: -10 }).defaultPrevented).toBe(true)
    hook.unmount()
    expect(wheel({ ctrlKey: true, deltaY: -10 }).defaultPrevented).toBe(false)
  })
  it('previews a pinch with CSS scaling and commits once it settles', () => {
    const { content, hook, shown, wheel } = setup()
    wheel({ ctrlKey: true, deltaY: -Math.log(1.2) / 0.01 })
    wheel({ ctrlKey: true, deltaY: -Math.log(1.25) / 0.01 })
    expect(shown()).toBeCloseTo(1.5)
    expect(hook.result.current.zoom).toBe(1)
    expect(Number(content.style.getPropertyValue(PREVIEW_PROPERTY))).toBeCloseTo(1.5)
    act(() => { vi.advanceTimersByTime(FIT_SETTLE_MS) })
    expect(hook.result.current.zoom).toBeCloseTo(1.5)
    expect(content.style.getPropertyValue(PREVIEW_PROPERTY)).toBe('')
  })
  it('commits immediately when there is no content to preview', () => {
    const { hook, viewport, wheel } = setup(true, false)
    wheel({ ctrlKey: true, deltaY: -Math.log(1.2) / 0.01 })
    expect(hook.result.current.zoom).toBeCloseTo(1.2)
    expect(viewport.scrollLeft).toBeCloseTo(20)
  })
})
