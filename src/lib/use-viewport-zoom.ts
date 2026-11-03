import { useCallback, useLayoutEffect, useRef, useState, type RefObject, type SetStateAction } from 'react'

// How long the viewport must stay the same size before the fitted zoom is
// committed. Until then the rendered pages are scaled with CSS, so dragging
// the sidebar does not re-render every page and PDF bitmap on each frame.
export const FIT_SETTLE_MS = 150
// Read by the stylesheet to scale each page while a refit is pending.
export const PREVIEW_PROPERTY = '--fit-preview'

// Manual zoom is allowed to overflow. Only a new viewport size (for example,
// dragging the sidebar) reapplies fitting, capped by the user's preferred zoom.
export function useViewportZoom(viewportRef: RefObject<HTMLElement | null>, pageWidth: number, enabled: boolean, contentRef?: RefObject<HTMLElement | null>) {
  const [state, setState] = useState({ zoom: 0.9, preferred: 0.9 })
  const latest = useRef(state)
  const pending = useRef<number | undefined>(undefined)

  const clearPreview = useCallback(() => {
    window.clearTimeout(pending.current)
    pending.current = undefined
    contentRef?.current?.style.removeProperty(PREVIEW_PROPERTY)
  }, [contentRef])

  // The new zoom is painted in this commit, so the CSS preview can go.
  useLayoutEffect(() => {
    latest.current = state
    if (pending.current === undefined) contentRef?.current?.style.removeProperty(PREVIEW_PROPERTY)
  }, [state, contentRef])

  const setZoom = useCallback((next: SetStateAction<number>) => {
    clearPreview()
    setState((current) => {
      const value = typeof next === 'function' ? next(current.zoom) : next
      return { zoom: value, preferred: value }
    })
  }, [clearPreview])

  useLayoutEffect(() => {
    const viewport = viewportRef.current
    if (!enabled || !viewport || pageWidth <= 0) return
    let previousWidth = -1
    const fitted = () => Math.min(latest.current.preferred, Math.max(1, viewport.clientWidth - 48) / pageWidth)
    const commit = () => {
      pending.current = undefined
      const zoom = fitted()
      if (zoom === latest.current.zoom) clearPreview()
      else setState((current) => ({ ...current, zoom }))
    }
    const fit = () => {
      // Ignore scrollbar/content changes caused by manual zoom. The outer
      // viewport width changes only when the workspace layout actually changes.
      const outerWidth = viewport.getBoundingClientRect().width
      if (outerWidth <= 0 || outerWidth === previousWidth) return
      const initial = previousWidth < 0
      previousWidth = outerWidth
      const content = contentRef?.current
      if (initial || !content) { commit(); return }
      content.style.setProperty(PREVIEW_PROPERTY, String(fitted() / latest.current.zoom))
      window.clearTimeout(pending.current)
      pending.current = window.setTimeout(commit, FIT_SETTLE_MS)
    }
    fit()
    const observer = new ResizeObserver(fit)
    observer.observe(viewport, { box: 'border-box' })
    return () => {
      observer.disconnect()
      clearPreview()
    }
  }, [enabled, pageWidth, viewportRef, contentRef, clearPreview])

  return [state.zoom, setZoom] as const
}
