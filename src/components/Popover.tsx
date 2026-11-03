import { useEffect, useId, useRef, useState, type ReactNode } from 'react'

type Props = {
  label: string
  icon: ReactNode
  children: ReactNode
  align?: 'left' | 'right'
}

// An icon button that reveals settings that are used occasionally.
export function Popover({ label, icon, children, align = 'right' }: Props) {
  const [open, setOpen] = useState(false)
  const root = useRef<HTMLDivElement>(null)
  const trigger = useRef<HTMLButtonElement>(null)
  const id = useId()

  useEffect(() => {
    if (!open) return
    const outside = (event: Event) => {
      if (!root.current?.contains(event.target as Node)) setOpen(false)
    }
    window.addEventListener('pointerdown', outside)
    window.addEventListener('focusin', outside)
    return () => {
      window.removeEventListener('pointerdown', outside)
      window.removeEventListener('focusin', outside)
    }
  }, [open])

  return <div className="popover" ref={root} onKeyDown={(event) => {
    if (event.key !== 'Escape' || !open) return
    event.preventDefault()
    event.stopPropagation()
    setOpen(false)
    trigger.current?.focus()
  }}>
    <button ref={trigger} type="button" className={`icon-button ${open ? 'is-active' : ''}`} aria-label={label} title={label}
      aria-expanded={open} aria-controls={open ? id : undefined} onClick={() => setOpen(!open)}>
      {icon}
    </button>
    {open && <div className={`popover-panel align-${align}`} id={id} role="dialog" aria-label={label}>{children}</div>}
  </div>
}
