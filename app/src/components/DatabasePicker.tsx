import Checklist from './Checklist'
import { ChevronDown, Database } from 'lucide-react'

type Props = {
  available: string[]
  unavailable?: string[]
  selection?: string[]
  onChange: (selection?: string[]) => void
  label: string
  allLabel: string
  disabled?: boolean
}

// An undefined selection means all, while [] is deliberately empty. Opening
// or changing the selection never starts a query.
export default function DatabasePicker({available, unavailable = [], selection, onChange,
  label, allLabel, disabled}: Props) {
  const active = selection ?? available
  const caption = !selection ? allLabel : !active.length ? 'Select databases'
    : active.length <= 2 ? active.map(id=>id+'.db').join(', ') : active.length+' databases'
  const toggle = (id: string) => {
    const next = available.filter(item=>item===id ? !active.includes(item) : active.includes(item))
    onChange(next.length===available.length ? undefined : next)
  }
  return <div className="database-picker">
    <Checklist className="database" disabled={disabled} title={label} label={label+': '+caption}
      trigger={<><Database aria-hidden="true"/><span>{caption}</span><ChevronDown aria-hidden="true"/></>}>
      {close=><>
      <label className="check-all">
        <input type="checkbox" checked={!selection}
          ref={node=>{ if (node) node.indeterminate = !!selection && active.length>0 && active.length<available.length }}
          onChange={()=>onChange(selection ? undefined : [])}/>
        {allLabel}
      </label>
      {available.map(id=><div className="check-option" key={id}>
        <label><input type="checkbox" checked={active.includes(id)} onChange={()=>toggle(id)}/>{id}.db</label>
        <button type="button" aria-label={'Only '+id+'.db'} onClick={()=>{onChange([id]);close()}}>Only</button>
      </div>)}
      {unavailable.map(id=><label key={id} className="database-disabled"><input type="checkbox" checked={false} disabled/>{id}.db (not installed)</label>)}
      </>}
    </Checklist>
  </div>
}
