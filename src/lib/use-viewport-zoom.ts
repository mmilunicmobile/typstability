import { useCallback, useLayoutEffect, useRef, useState, type RefObject, type SetStateAction } from 'react'

type ScrollAnchor = { page: HTMLElement; offset: number; viewportY: number }

// Manual zoom is allowed to overflow. Only a new viewport size (for example,
// dragging the sidebar) reapplies fitting, capped by the user's preferred zoom.
export function useViewportZoom(viewportRef: RefObject<HTMLElement | null>, pageWidth: number, enabled: boolean) {
  const [state, setState] = useState({ zoom: 0.9, preferred: 0.9 })
  const { zoom } = state
  const renderedState = useRef(state)
  const pendingAnchor = useRef<ScrollAnchor | null>(null)
  const setZoom = useCallback((next: SetStateAction<number>) => {
    setState((current) => {
      const value = typeof next === 'function' ? next(current.zoom) : next
      return { zoom: value, preferred: value }
    })
  }, [])

  useLayoutEffect(() => {
    renderedState.current = state
    const anchor = pendingAnchor.current
    pendingAnchor.current = null
    const viewport = viewportRef.current
    if (!viewport || !anchor || !viewport.contains(anchor.page)) return
    // Page heights above the visible page change too. Restore a point on the
    // page itself rather than scaling scrollTop (which also includes margins).
    const viewportTop = viewport.getBoundingClientRect().top
    const pageTop = anchor.page.getBoundingClientRect().top
    const behavior = viewport.style.scrollBehavior
    viewport.style.scrollBehavior = 'auto'
    viewport.scrollTop += pageTop + anchor.offset * zoom - viewportTop - anchor.viewportY
    viewport.style.scrollBehavior = behavior
  }, [state, zoom, viewportRef])

  useLayoutEffect(() => {
    const viewport = viewportRef.current
    if (!enabled || !viewport || pageWidth <= 0) return
    let previousWidth = -1
    const fit = () => {
      // Ignore scrollbar/content changes caused by manual zoom. The outer
      // viewport width changes only when the workspace layout actually changes.
      const outerWidth = viewport.getBoundingClientRect().width
      if (outerWidth <= 0 || outerWidth === previousWidth) return
      previousWidth = outerWidth
      const availableWidth = Math.max(1, viewport.clientWidth - 48)
      const current = renderedState.current
      const nextZoom = Math.min(current.preferred, availableWidth / pageWidth)
      pendingAnchor.current = null
      if (nextZoom !== current.zoom) {
        const viewportTop = viewport.getBoundingClientRect().top
        for (const page of viewport.querySelectorAll<HTMLElement>('.page-shell')) {
          const bounds = page.getBoundingClientRect()
          if (bounds.bottom <= viewportTop || bounds.top >= viewportTop + viewport.clientHeight) continue
          const clientY = Math.max(viewportTop, bounds.top)
          pendingAnchor.current = { page, offset: (clientY - bounds.top) / current.zoom, viewportY: clientY - viewportTop }
          break
        }
        setState((latest) => ({ ...latest, zoom: nextZoom }))
      }
    }
    fit()
    const observer = new ResizeObserver(fit)
    observer.observe(viewport, { box: 'border-box' })
    return () => { observer.disconnect(); pendingAnchor.current = null }
  }, [enabled, pageWidth, viewportRef])

  return [zoom, setZoom] as const
}
