import { useEffect, useId, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'

type Props = {
  label: string
  title?: string
  className: string
  disabled?: boolean
  trigger: ReactNode
  children: (close: () => void) => ReactNode
}

// Keep the checklist outside scrolling tables, but inside the native dialog's
// focus scope when opened from a sample preview.
export default function Checklist({label, title, className, disabled, trigger, children}: Props) {
  const panelId = useId()
  const [open, setOpen] = useState(false)
  const button = useRef<HTMLButtonElement>(null)
  const panel = useRef<HTMLDivElement>(null)
  function close() {
    setOpen(false)
    button.current?.focus({preventScroll:true})
  }
  useLayoutEffect(()=>{
    const anchor = button.current
    const list = panel.current
    if (!open || !anchor || !list) return
    const {left, top, bottom} = anchor.getBoundingClientRect()
    const below = window.innerHeight-bottom
    const above = below < list.offsetHeight+14 && top > below
    Object.assign(list.style, {
      left: Math.max(8,Math.min(left, window.innerWidth-list.offsetWidth-8))+'px',
      top: above ? 'auto' : bottom+4+'px',
      bottom: above ? window.innerHeight-top+4+'px' : 'auto',
      maxHeight: Math.max(80,(above ? top : below)-12)+'px',
    })
    list.querySelector('input')?.focus({preventScroll:true})
  },[open])
  useEffect(()=>{
    if (!open) return
    function outside(event: Event) {
      const target = event.target as Node
      if (!button.current?.contains(target) && !panel.current?.contains(target)) setOpen(false)
    }
    function dismiss() { setOpen(false) }
    document.addEventListener('pointerdown', outside)
    document.addEventListener('focusin', outside)
    document.addEventListener('scroll', outside, true)
    window.addEventListener('resize', dismiss)
    return ()=>{
      document.removeEventListener('pointerdown', outside)
      document.removeEventListener('focusin', outside)
      document.removeEventListener('scroll', outside, true)
      window.removeEventListener('resize', dismiss)
    }
  },[open])
  return <>
    <button ref={button} className={className+'-toggle'} type="button" disabled={disabled}
      aria-label={label} aria-expanded={open} aria-controls={open ? panelId : undefined}
      title={title || label} onClick={()=>setOpen(!open)}>
      {trigger}
    </button>
    {open && createPortal(
      <div className={'checklist '+className+'-list'} ref={panel} id={panelId} role="group"
        aria-label={title || label} onKeyDown={event=>{
          if (event.key==='Escape') {
            event.preventDefault()
            event.stopPropagation()
            close()
          }
        }}>
        {children(close)}
      </div>, button.current?.closest('dialog') ?? document.body)}
  </>
}
