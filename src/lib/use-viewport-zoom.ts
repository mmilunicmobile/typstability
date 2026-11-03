import { useCallback, useLayoutEffect, useRef, useState, type RefObject, type SetStateAction } from 'react'
import { flushSync } from 'react-dom'

// How long the zoom must stay unchanged before it is committed. Until then
// the rendered pages are scaled with CSS, so dragging the sidebar or pinching
// does not re-render every page and PDF bitmap on each frame.
export const FIT_SETTLE_MS = 150
// Read by the stylesheet to scale each page while a zoom change is pending.
export const PREVIEW_PROPERTY = '--fit-preview'

type ZoomState = { zoom: number; preferred: number }

// Manual zoom is allowed to overflow. Only a new viewport size (for example,
// dragging the sidebar) reapplies fitting, capped by the user's preferred zoom.
export function useViewportZoom(viewportRef: RefObject<HTMLElement | null>, pageWidth: number, enabled: boolean, contentRef?: RefObject<HTMLElement | null>) {
  const [state, setState] = useState<ZoomState>({ zoom: 0.9, preferred: 0.9 })
  // The rendered state, and the state the pending preview will commit.
  const latest = useRef(state)
  const target = useRef(state)
  const pending = useRef<number | undefined>(undefined)

  const clearPreview = useCallback(() => {
    window.clearTimeout(pending.current)
    pending.current = undefined
    target.current = latest.current
    contentRef?.current?.style.removeProperty(PREVIEW_PROPERTY)
  }, [contentRef])

  // The new zoom is painted in this commit, so the CSS preview can go.
  useLayoutEffect(() => {
    latest.current = state
    if (pending.current !== undefined) return
    target.current = state
    contentRef?.current?.style.removeProperty(PREVIEW_PROPERTY)
  }, [state, contentRef])

  const commit = useCallback(() => {
    pending.current = undefined
    if (target.current.zoom === latest.current.zoom) {
      latest.current = target.current
      clearPreview()
    } else setState(target.current)
  }, [clearPreview])

  // Show the target zoom immediately and commit it once changes settle.
  // Returns false when there is no content to scale.
  const preview = useCallback((next: ZoomState) => {
    const content = contentRef?.current
    if (!content) return false
    target.current = next
    content.style.setProperty(PREVIEW_PROPERTY, String(next.zoom / latest.current.zoom))
    window.clearTimeout(pending.current)
    pending.current = window.setTimeout(commit, FIT_SETTLE_MS)
    return true
  }, [commit, contentRef])

  const setZoom = useCallback((next: SetStateAction<number>) => {
    clearPreview()
    setState((current) => {
      const value = typeof next === 'function' ? next(current.zoom) : next
      return { zoom: value, preferred: value }
    })
  }, [clearPreview])

  // For continuous gestures. The new scale is laid out before this returns,
  // so callers can measure the page and keep the pointer anchored.
  const previewZoom = useCallback((value: number) => {
    if (!preview({ zoom: value, preferred: value })) flushSync(() => setZoom(value))
  }, [preview, setZoom])

  // The zoom on screen, which runs ahead of `zoom` while a preview is pending.
  const displayedZoom = useCallback(() => target.current.zoom, [])

  useLayoutEffect(() => {
    const viewport = viewportRef.current
    if (!enabled || !viewport || pageWidth <= 0) return
    let previousWidth = -1
    const fit = () => {
      // Ignore scrollbar/content changes caused by manual zoom. The outer
      // viewport width changes only when the workspace layout actually changes.
      const outerWidth = viewport.getBoundingClientRect().width
      if (outerWidth <= 0 || outerWidth === previousWidth) return
      const initial = previousWidth < 0
      previousWidth = outerWidth
      const { preferred } = target.current
      const next = { zoom: Math.min(preferred, Math.max(1, viewport.clientWidth - 48) / pageWidth), preferred }
      if (initial || !preview(next)) {
        target.current = next
        commit()
      }
    }
    fit()
    const observer = new ResizeObserver(fit)
    observer.observe(viewport, { box: 'border-box' })
    return () => {
      observer.disconnect()
      clearPreview()
    }
  }, [enabled, pageWidth, viewportRef, preview, commit, clearPreview])

  return { zoom: state.zoom, setZoom, previewZoom, displayedZoom }
}
