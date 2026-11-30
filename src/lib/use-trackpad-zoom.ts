import { useEffect, type RefObject } from 'react'

type GestureEvent = Event & { scale: number; clientX: number; clientY: number }
const clampZoom = (value: number) => Math.min(5, Math.max(0.1, value))

// `previewZoom` must lay out the new scale before it returns (see
// useViewportZoom), so the pointer anchor can be restored in the same event.
export function useTrackpadZoom(viewportRef: RefObject<HTMLElement | null>, displayedZoom: () => number,
  previewZoom: (zoom: number) => void, enabled: boolean) {
  useEffect(() => {
    const viewport = viewportRef.current
    if (!enabled || !viewport) return
    let gestureStartZoom: number | null = null
    const applyZoom = (value: number, event: { target: EventTarget | null; clientX: number; clientY: number }) => {
      if (!Number.isFinite(value)) return
      const next = clampZoom(value)
      const previous = displayedZoom()
      if (next === previous) return
      const page = event.target instanceof Element ? event.target.closest<HTMLElement>('.page-shell') : null
      const before = page?.getBoundingClientRect()
      previewZoom(next)
      if (!page || !before || !page.isConnected) return
      // Keep the same document point beneath the pointer after layout changes.
      const x = (event.clientX - before.left) / previous
      const y = (event.clientY - before.top) / previous
      const after = page.getBoundingClientRect()
      const behavior = viewport.style.scrollBehavior
      viewport.style.scrollBehavior = 'auto'
      viewport.scrollLeft += after.left + x * next - event.clientX
      viewport.scrollTop += after.top + y * next - event.clientY
      viewport.style.scrollBehavior = behavior
    }
    const onWheel = (event: WheelEvent) => {
      // Browsers expose trackpad pinches as Ctrl+wheel. Ordinary two-finger
      // scrolling remains native, including horizontal pan and momentum.
      if (!event.ctrlKey || !event.cancelable) return
      event.preventDefault()
      if (gestureStartZoom !== null) return
      const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? viewport.clientHeight : 1
      const delta = Math.max(-200, Math.min(200, event.deltaY * unit))
      applyZoom(displayedZoom() * Math.exp(-delta * 0.01), event)
    }
    const onGestureStart = (event: Event) => {
      event.preventDefault()
      gestureStartZoom = displayedZoom()
    }
    const onGestureChange = (event: Event) => {
      event.preventDefault()
      const gesture = event as GestureEvent
      if (gestureStartZoom !== null && Number.isFinite(gesture.scale) && gesture.scale > 0) {
        applyZoom(gestureStartZoom * gesture.scale, gesture)
      }
    }
    const onGestureEnd = (event: Event) => { event.preventDefault(); gestureStartZoom = null }
    viewport.addEventListener('wheel', onWheel, { passive: false })
    viewport.addEventListener('gesturestart', onGestureStart, { passive: false })
    viewport.addEventListener('gesturechange', onGestureChange, { passive: false })
    viewport.addEventListener('gestureend', onGestureEnd, { passive: false })
    return () => {
      viewport.removeEventListener('wheel', onWheel)
      viewport.removeEventListener('gesturestart', onGestureStart)
      viewport.removeEventListener('gesturechange', onGestureChange)
      viewport.removeEventListener('gestureend', onGestureEnd)
    }
  }, [enabled, displayedZoom, previewZoom, viewportRef])
}
