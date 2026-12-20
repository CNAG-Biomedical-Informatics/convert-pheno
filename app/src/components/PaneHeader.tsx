import { ArrowLeft, X, type LucideIcon } from 'lucide-react'

export default function PaneHeader({title,onClose,backTo,icon: Icon}: {title:string; onClose:()=>void; backTo?:string; icon?:LucideIcon}) {
  return <header className="pane-top">
    <h1>{Icon && <Icon aria-hidden="true"/>}{title}</h1>
    {backTo ? <button className="pane-back" type="button" onClick={onClose}><ArrowLeft aria-hidden="true"/>Back to {backTo}</button>
      : <button type="button" aria-label={'Close '+title} title="Return to workspace" onClick={onClose}>
      <X aria-hidden="true"/>
    </button>}
  </header>
}
