import { useId, useLayoutEffect, useRef, type ReactNode } from 'react'
import { X } from 'lucide-react'

export default function Modal({title,children,onClose,className='',suspended=false,closable=true}: {
  title:string; children:ReactNode; onClose:()=>void; className?:string; suspended?:boolean; closable?:boolean
}) {
  const titleId = useId()
  const dialog = useRef<HTMLDialogElement>(null)
  // A modal remains in the top layer even if its parent is hidden. Suspend
  // it while looking up a sample term without losing table filters or paging.
  useLayoutEffect(()=>{
    const node = dialog.current!
    if (suspended) {
      if (node.close) node.close(); else node.removeAttribute('open')
    } else if (!node.open) {
      if (node.showModal) node.showModal(); else node.setAttribute('open','')
    }
  },[suspended])
  return <dialog aria-modal="true" aria-labelledby={titleId} className={'desk-modal '+className}
    onCancel={event=>{event.preventDefault();if(closable) onClose()}} ref={dialog}>
    <header><h2 id={titleId}>{title}</h2>{closable && <button aria-label={'Close '+title} title="Close" onClick={onClose}><X aria-hidden="true"/></button>}</header>
    {children}
  </dialog>
}
