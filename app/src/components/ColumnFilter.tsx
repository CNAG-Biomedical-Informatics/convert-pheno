import { useState } from 'react'
import { Search } from 'lucide-react'

type Props = {
  label: string
  values: string[]
  applied?: Set<string>
  onApply: (selection?: Set<string>) => void
}

export function displayValue(value: string) {
  return value === '' ? '(Blanks)' : value
}

const collator = new Intl.Collator(undefined, {numeric:true, sensitivity:'base'})

export default function ColumnFilter({label, values, applied, onApply}: Props) {
  const [query, setQuery] = useState('')
  const [selection, setSelection] = useState(applied)
  const [limit, setLimit] = useState(100)
  const counts = new Map<string,number>()
  for (const value of values) counts.set(value, (counts.get(value) ?? 0)+1)
  // Keep excluded values visible so another filter can't silently erase a selection.
  applied?.forEach(value=>{if (!counts.has(value)) counts.set(value, 0)})
  const search = query.trim().toLocaleLowerCase()
  const matches = [...counts.keys()].filter(value=>displayValue(value).toLocaleLowerCase().includes(search))
    .sort((a,b)=>{
      if (applied && applied.has(a)!==applied.has(b)) return applied.has(a) ? -1 : 1
      return a==='' ? 1 : b==='' ? -1 : collator.compare(a,b)
    })
  const checked = selection ?? new Set(matches)
  const selected = matches.filter(value=>checked.has(value)).length
  const all = !!matches.length && selected === matches.length
  function toggle(keys: string[], add: boolean) {
    const next = new Set(checked)
    for (const key of keys) {
      if (add) next.add(key)
      else next.delete(key)
    }
    setSelection(next)
  }
  function apply() {
    if (checked.size) onApply(checked.size===counts.size ? undefined : checked)
  }

  return <>
    <strong title={label}>{label}</strong>
    <div className="check-search">
      <Search aria-hidden="true"/>
      <input type="search" aria-label={'Search values in '+label} placeholder="Find values"
        value={query} onChange={event=>{setQuery(event.target.value); setLimit(100)}}
        onKeyDown={event=>{if(event.key==='Enter'){event.preventDefault(); apply()}}}/>
    </div>
    <label className="check-all">
      <input type="checkbox" checked={all} disabled={!matches.length}
        ref={node=>{ if (node) node.indeterminate = !all && selected>0 }}
        onChange={()=>toggle(matches,!all)}/>
      {search ? 'Select matches' : 'Select all'} ({matches.length})
    </label>
    <div className="check-values">
      {matches.slice(0,limit).map(value=>{
        const text = displayValue(value)
        return <div key={value} className="check-option">
          <label>
            <input type="checkbox" checked={checked.has(value)} onChange={()=>toggle([value],!checked.has(value))}/>
            <span title={text}>{text}</span><small aria-hidden="true">{counts.get(value)}</small>
          </label>
          <button type="button" aria-label={'Only '+text} onClick={()=>onApply(new Set([value]))}>Only</button>
        </div>
      })}
      {!matches.length && <span>No matching values</span>}
      {matches.length>limit && <button type="button" onClick={()=>setLimit(limit+100)}>Show more</button>}
    </div>
    <div className="check-actions">
      <button type="button" onClick={()=>onApply()}>Clear filter</button>
      <button type="button" className="primary" disabled={!checked.size} onClick={apply}>Apply ({checked.size})</button>
    </div>
  </>
}
