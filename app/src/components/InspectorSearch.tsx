import { useState } from 'react'
import { Search } from 'lucide-react'
import type { TermSearchRequest } from './TermSearch'

// Only extract labelled terms from structures. Never submit the entire cell
// or a record, and do not infer a vocabulary from an arbitrary identifier.
function inspectionLabels(value: unknown) {
  const labels = new Set<string>()
  function add(text: string) {
    const label = text.trim()
    if (label && label.length <= 256 && !/[\x00-\x1f]/.test(label)) labels.add(label)
  }
  function visit(item: unknown) {
    if (!item || typeof item !== 'object') return
    if ('label' in item && 'id' in item && typeof item.label === 'string') add(item.label)
    Object.values(item).forEach(visit)
  }
  if (typeof value === 'string') add(value)
  else visit(value)
  return [...labels]
}

export default function InspectorSearch({value, onSearch}: {value: unknown; onSearch:(request:TermSearchRequest)=>void}) {
  const choices = inspectionLabels(value)
  const [selected, setSelected] = useState('')
  if (!choices.length) return null
  const label = choices.includes(selected) ? selected : choices[0]
  return <div className="inspector-search">
    {choices.length > 1 && <select aria-label="Term to inspect" value={label} onChange={event=>setSelected(event.target.value)}>
      {choices.map(text=><option key={text} value={text}>{text}</option>)}
    </select>}
    <button type="button" className="text-button" title={'Look up '+label+' in local databases'}
      onClick={()=>onSearch({database:'all',query:label})}>
      <Search aria-hidden="true"/>Search this label
    </button>
  </div>
}
