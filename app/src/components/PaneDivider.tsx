import { useEffect, useRef, useState, type ReactNode } from 'react'

type Props = {
  label: string; controls: string; side: 'left' | 'right'
  width: number; min: number; max: number; initial: number; onResize: (width: number) => void
}

export default function PaneDivider({label, controls, side, width, min, max, initial, onResize}: Props) {
  const drag = useRef<{ pointer: number; x: number; width: number } | null>(null)
  const direction = side === 'left' ? 1 : -1
  const resize = (next: number) => onResize(Math.max(min, Math.min(max, next)))
  return <div className="navigation-divider" role="separator" aria-label={label} aria-controls={controls}
    aria-orientation="vertical" aria-valuemin={min} aria-valuemax={max} aria-valuenow={width} tabIndex={0}
    title="Drag to resize; double-click to reset"
    onPointerDown={event => {
      if (event.button !== 0 || drag.current) return
      event.preventDefault()
      event.currentTarget.focus()
      event.currentTarget.setPointerCapture(event.pointerId)
      drag.current = { pointer: event.pointerId, x: event.clientX, width }
    }}
    onPointerMove={event => {
      const start = drag.current
      if (start?.pointer === event.pointerId) resize(start.width + direction * (event.clientX - start.x))
    }}
    onPointerUp={event => {
      if (drag.current?.pointer !== event.pointerId) return
      if (event.currentTarget.hasPointerCapture(event.pointerId)) event.currentTarget.releasePointerCapture(event.pointerId)
      drag.current = null
    }}
    onPointerCancel={() => { drag.current = null }}
    onLostPointerCapture={() => { drag.current = null }}
    onDoubleClick={() => onResize(initial)}
    onKeyDown={event => {
      const next = { ArrowLeft: width - 10 * direction, ArrowRight: width + 10 * direction, Home: min, End: max, Enter: initial }[event.key]
      if (next !== undefined) { event.preventDefault(); resize(next) }
    }}
  />
}

// Keep drag updates local: the data table need not render at every pointer move.
export function InspectorPane({navigation, children}: {navigation: number; children: ReactNode}) {
  const initial = 344
  const [preferred, setPreferred] = useState(initial)
  const [viewport, setViewport] = useState(window.innerWidth)
  useEffect(() => {
    const resize = () => setViewport(window.innerWidth)
    window.addEventListener('resize', resize)
    return () => window.removeEventListener('resize', resize)
  }, [])
  if (!children) return null
  // Reserve space for the preview and both divider handles.
  const max = Math.max(240, viewport - navigation - 440)
  const width = Math.min(max, preferred)
  return <>
    <PaneDivider label="Resize record inspector" controls="record-inspector" side="right"
      width={width} min={240} max={max} initial={initial} onResize={setPreferred}/>
    <aside id="record-inspector" className="record-inspector" aria-label="Record inspector" style={{width}}>
      {children}
    </aside>
  </>
}
