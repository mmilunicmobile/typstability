import { useEffect, useRef } from 'react'
import type { EditorDocument, TypstElement } from '../types'
import { compileTypstSvg } from '../typst/client'
import { TYPST_TOP_HEADROOM } from '../typst/source'

type Update = (updater: (current: EditorDocument) => EditorDocument, record?: boolean) => void

export function useBackgroundPreviews(document: EditorDocument, selectedPageId: string | undefined,
  selectedId: string | undefined, epoch: number, enabled: boolean, update: Update) {
  const requests = useRef(new Map<string, { key: string; controller: AbortController; timer: number }>())
  useEffect(() => {
    const desired = new Set<string>()
    if (enabled) for (const page of document.pages) for (const element of page.elements) {
      if (element.kind !== 'typst' || (page.id === selectedPageId && element.id === selectedId)) continue
      const { id, source, width, height } = element
      const prelude = document.prelude
      const pageFill = element.pageFill ?? ''
      if (element.previewSvg && element.previewSource === source && element.previewWidth === width
        && element.previewHeight === height && element.previewPrelude === prelude
        && element.previewHeadroom === TYPST_TOP_HEADROOM && element.previewPageFill === pageFill) continue
      const requestId = JSON.stringify([epoch, page.id, id])
      const key = JSON.stringify([source, width, height, prelude, pageFill])
      desired.add(requestId)
      const previous = requests.current.get(requestId)
      if (previous?.key === key) continue
      if (previous) { window.clearTimeout(previous.timer); previous.controller.abort() }
      const controller = new AbortController()
      const apply = (patch: Partial<TypstElement>) => {
        if (controller.signal.aborted) return
        update((current) => ({ ...current, pages: current.pages.map((candidate) => candidate.id === page.id ? {
          ...candidate, elements: candidate.elements.map((item) => item.kind === 'typst' && item.id === id
            && item.source === source && item.width === width && item.height === height
            && current.prelude === prelude && (item.pageFill ?? '') === pageFill ? { ...item, ...patch } : item),
        } : candidate) }), false)
      }
      const timer = window.setTimeout(() => {
        void compileTypstSvg(source, width, height, prelude, pageFill, { signal: controller.signal, priority: 'background' })
          .then((previewSvg) => apply({ previewSvg, previewSource: source, previewWidth: width, previewHeight: height,
            previewPrelude: prelude, previewPageFill: pageFill, previewHeadroom: TYPST_TOP_HEADROOM, error: undefined }))
          .catch((error: unknown) => apply({ error: error instanceof Error ? error.message : String(error) }))
      }, 150)
      requests.current.set(requestId, { key, controller, timer })
    }
    for (const [id, request] of requests.current) if (!desired.has(id)) {
      window.clearTimeout(request.timer)
      request.controller.abort()
      requests.current.delete(id)
    }
  }, [document.pages, document.prelude, selectedPageId, selectedId, epoch, enabled, update])

  useEffect(() => {
    const pending = requests.current
    return () => {
      for (const request of pending.values()) { window.clearTimeout(request.timer); request.controller.abort() }
      pending.clear()
    }
  }, [])
}
