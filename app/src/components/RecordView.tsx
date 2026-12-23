import { useState } from 'react'
import { ChevronLeft, ChevronRight, ListTree, Network } from 'lucide-react'
import CopyButton from './CopyButton'
import RecordDiagram from './RecordDiagram'
import { isObject, literal, recordSummary } from './recordSummary'
import './recordView.css'

function Summary({value}: {value: Record<string, unknown>}) {
  const {excluded, label, code, amount} = recordSummary(value)
  return <span className="record-summary">
    {excluded && <strong>Excluded</strong>}
    {label}{code && <code>{code}</code>}
    {amount && <b>{amount}</b>}
  </span>
}

function Entry({name, value}: {name: string; value: unknown}) {
  const [open, setOpen] = useState(false)
  if (value === null || typeof value !== 'object') {
    return <div className="record-pair"><span>{name}</span>
      <span data-type={value === null ? 'null' : typeof value}>{literal(value)}</span>
    </div>
  }
  const array = Array.isArray(value)
  const size = array ? value.length : Object.keys(value).length
  return <div className="record-branch">
    <button type="button" aria-expanded={open} disabled={!size} onClick={() => setOpen(!open)}>
      <ChevronRight aria-hidden="true"/><span>{name}</span>
      {isObject(value) && <Summary value={value}/>}
      <small>{size} {array ? size === 1 ? 'item' : 'items' : size === 1 ? 'field' : 'fields'}</small>
    </button>
    {open && <ObjectFields value={value}/>}
  </div>
}

// Each level opens independently. Large arrays never mount all their children
// just because the user expanded one field.
export function ObjectFields({value}: {value: object}) {
  const [limit, setLimit] = useState(30)
  const keys = Object.keys(value)
  if (keys.indexOf('id') > 0) keys.unshift(...keys.splice(keys.indexOf('id'),1))
  return <div className="record-fields">
    {!keys.length && <small>{Array.isArray(value) ? 'Empty list' : 'Empty object'}</small>}
    {keys.slice(0, limit).map(key => <Entry key={key} name={Array.isArray(value) ? '#'+(Number(key)+1) : key}
      value={(value as Record<string,unknown>)[key]}/>)}
    {keys.length > limit && <button className="record-more" onClick={()=>setLimit(limit+30)}>
      Show {Math.min(keys.length-limit,30)} more</button>}
  </div>
}

export function InspectedObject({value, text, name = 'Record'}: {value: object; text?: string; name?: string}) {
  const [view,setView] = useState<'fields' | 'diagram' | 'raw'>('fields')
  return <>
    <div className="record-switch">
      <button aria-pressed={view==='fields'} onClick={()=>setView('fields')}><ListTree/>Fields</button>
      <button aria-pressed={view==='diagram'} onClick={()=>setView('diagram')}><Network/>Diagram</button>
      <button aria-pressed={view==='raw'} onClick={()=>setView('raw')}>Raw</button>
    </div>
    {view==='raw' ? <pre>{text ?? JSON.stringify(value,null,2)}</pre> :
      view==='diagram' ? <RecordDiagram value={value} name={name}/> : <ObjectFields value={value}/>}
  </>
}

export default function RecordView({records, diagram}: {records: Record<string,unknown>[]; diagram?: boolean}) {
  const [selected, setSelected] = useState(0)
  const index = selected < records.length ? selected : 0
  const record = records[index]
  if (!record) return <p>No complete records in this preview.</p>
  return <section className="record-browser" aria-label="Record details">
    <div className="record-browser-bar">
      <button aria-label="Previous record" disabled={!index} onClick={()=>setSelected(index-1)}><ChevronLeft/></button>
      <select aria-label="Select record" value={index} onChange={event=>setSelected(Number(event.target.value))}>
        {records.map(({id}, i) => <option key={i} value={i}>
          Record {i+1}{typeof id === 'string' || typeof id === 'number' ? ' · '+id : ''}
        </option>)}
      </select>
      <button aria-label="Next record" disabled={index+1===records.length} onClick={()=>setSelected(index+1)}><ChevronRight/></button>
      <span>{index+1} / {records.length}</span>
      <CopyButton text={JSON.stringify(record,null,2)} label="Copy record as JSON"/>
    </div>
    {diagram ? <RecordDiagram key={index} name={'Record '+(index+1)} value={record}/> :
      <ObjectFields key={index} value={record}/>}
  </section>
}
