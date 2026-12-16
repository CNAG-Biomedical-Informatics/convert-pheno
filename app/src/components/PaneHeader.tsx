import { ArrowLeft, X } from 'lucide-react'

export default function PaneHeader({title,onClose,backTo}: {title:string; onClose:()=>void; backTo?:string}) {
  return <header className="pane-top">
    <h1>{title}</h1>
    {backTo ? <button className="pane-back" type="button" onClick={onClose}><ArrowLeft aria-hidden="true"/>Back to {backTo}</button>
      : <button type="button" aria-label={'Close '+title} title="Return to workspace" onClick={onClose}>
      <X aria-hidden="true"/>
    </button>}
  </header>
}
