import { useEffect, useRef, useState } from 'react'
import { useDocumentVisible } from './use-document-visible'

/** Keep page geometry mounted, but render expensive artwork only near its scrollport. */
export function useNearViewport<T extends HTMLElement>() {
  const visible = useDocumentVisible()
  const ref = useRef<T>(null)
  const [near, setNear] = useState(() => typeof IntersectionObserver === 'undefined')
  useEffect(() => {
    const element = ref.current
    if (!element || typeof IntersectionObserver === 'undefined') return
    const observer = new IntersectionObserver(([entry]) => setNear(entry.isIntersecting), {
      root: element.closest('.document-scroll, .page-rail'), rootMargin: '300px',
    })
    observer.observe(element)
    return () => observer.disconnect()
  }, [])
  return { ref, near: near && visible, visible }
}
