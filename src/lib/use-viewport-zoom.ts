import { useCallback, useLayoutEffect, useRef, useState, type RefObject, type SetStateAction } from 'react'
import { flushSync } from 'react-dom'

// How long the zoom must stay unchanged before it is committed. Until then
// the rendered pages are scaled with CSS, so dragging the sidebar or pinching
// does not re-render every page and PDF bitmap on each frame.
export const FIT_SETTLE_MS = 150
// Read by the stylesheet to scale each page while a zoom change is pending.
export const PREVIEW_PROPERTY = '--fit-preview'

type ZoomState = { zoom: number; preferred: number }
// A point on the topmost visible page, as a fraction of that page's height.
type ScrollAnchor = { page: HTMLElement; fraction: number; viewportY: number }

function captureAnchor(viewport: HTMLElement | null): ScrollAnchor | null {
  if (!viewport) return null
  const viewportTop = viewport.getBoundingClientRect().top
  for (const page of viewport.querySelectorAll<HTMLElement>('.page-shell')) {
    const bounds = page.getBoundingClientRect()
    if (bounds.bottom <= viewportTop || bounds.top >= viewportTop + viewport.clientHeight) continue
    const clientY = Math.max(viewportTop, bounds.top)
    const height = bounds.bottom - bounds.top
    return { page, fraction: height > 0 ? (clientY - bounds.top) / height : 0, viewportY: clientY - viewportTop }
  }
  return null
}

// Page heights above the visible page change too. Restore a point on the page
// itself rather than scaling scrollTop (which also includes fixed margins).
function restoreAnchor(viewport: HTMLElement | null, anchor: ScrollAnchor | null) {
  if (!viewport || !anchor || !viewport.contains(anchor.page)) return
  const viewportTop = viewport.getBoundingClientRect().top
  const bounds = anchor.page.getBoundingClientRect()
  const behavior = viewport.style.scrollBehavior
  viewport.style.scrollBehavior = 'auto'
  viewport.scrollTop += bounds.top + anchor.fraction * (bounds.bottom - bounds.top) - viewportTop - anchor.viewportY
  viewport.style.scrollBehavior = behavior
}

// Manual zoom is allowed to overflow. Only a new viewport size (for example,
// dragging the sidebar) reapplies fitting, capped by the user's preferred zoom.
export function useViewportZoom(viewportRef: RefObject<HTMLElement | null>, pageWidth: number, enabled: boolean, contentRef?: RefObject<HTMLElement | null>) {
  const [state, setState] = useState<ZoomState>({ zoom: 0.9, preferred: 0.9 })
  // The rendered state, and the state the pending preview will commit.
  const latest = useRef(state)
  const target = useRef(state)
  const pending = useRef<number | undefined>(undefined)
  const pendingAnchor = useRef<ScrollAnchor | null>(null)

  const clearPreview = useCallback(() => {
    window.clearTimeout(pending.current)
    pending.current = undefined
    target.current = latest.current
    contentRef?.current?.style.removeProperty(PREVIEW_PROPERTY)
  }, [contentRef])

  // The new zoom is painted in this commit, so the CSS preview can go (or be
  // rescaled relative to it, if another change is already pending).
  useLayoutEffect(() => {
    latest.current = state
    const content = contentRef?.current
    if (pending.current === undefined) {
      target.current = state
      content?.style.removeProperty(PREVIEW_PROPERTY)
    } else content?.style.setProperty(PREVIEW_PROPERTY, String(target.current.zoom / state.zoom))
    const anchor = pendingAnchor.current
    pendingAnchor.current = null
    restoreAnchor(viewportRef.current, anchor)
  }, [state, contentRef, viewportRef])

  const commit = useCallback(() => {
    pending.current = undefined
    if (target.current.zoom === latest.current.zoom) {
      latest.current = target.current
      clearPreview()
    } else {
      pendingAnchor.current = captureAnchor(viewportRef.current)
      setState(target.current)
    }
  }, [clearPreview, viewportRef])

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
      const { preferred, zoom: shown } = target.current
      const next = { zoom: Math.min(preferred, Math.max(1, viewport.clientWidth - 48) / pageWidth), preferred }
      if (!initial && next.zoom === shown) return
      const anchor = initial ? null : captureAnchor(viewport)
      if (!initial && preview(next)) restoreAnchor(viewport, anchor)
      else {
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
      pendingAnchor.current = null
    }
  }, [enabled, pageWidth, viewportRef, preview, commit, clearPreview])

  return { zoom: state.zoom, setZoom, previewZoom, displayedZoom }
}
