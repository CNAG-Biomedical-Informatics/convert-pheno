import { useState } from 'react'
import { ArrowRight, ChevronLeft, ChevronRight } from 'lucide-react'
import type { MappingTestResult } from '../types'
import { decisionReason, fieldLabel } from '../terminology'
import { InspectedObject } from './RecordView'

export default function MappingPreview({result}: {result: MappingTestResult}) {
  const [position,setPosition] = useState(0)
  const [filter,setFilter] = useState('')
  const rows = result.rowPreviews || []
  const index = position < rows.length ? position : 0
  const row = rows[index]
  if (!row) return <p>No per-row details available for this preview.</p>
  // Never zip the two arrays: a missing required field can suppress a record.
  const output = row.individualIndex === undefined ? undefined : result.individuals[row.individualIndex]
  const checks = row.checks.filter(check=>!filter || filter===check.kind)
  const omissions = !filter || filter==='omissions' ? row.omissions : []
  return <section className="mapping-preview" aria-label="Sample transformations">
    <div className="preview-row-nav">
      <button aria-label="Previous input row" disabled={!index} onClick={()=>setPosition(index-1)}><ChevronLeft/></button>
      <strong>Row {row.row} of {result.inputRows}</strong>
      <button aria-label="Next input row" disabled={index+1===rows.length} onClick={()=>setPosition(index+1)}><ChevronRight/></button>
      <ArrowRight aria-hidden="true"/>
      <span>{row.individualIndex === undefined ? 'No individual written' :
        output ? 'Individual '+String(output.id ?? row.individualIndex+1) : 'Outside the output preview'}</span>
      <select aria-label="Show checks" value={filter} onChange={event=>setFilter(event.target.value)}>
        <option value="">All checks</option>
        <option value="field">Fields</option>
        <option value="terminology">Terminology</option>
        <option value="relationship">Relationships</option>
        <option value="omissions">Skipped or excluded</option>
      </select>
    </div>
    {row.truncated && <p className="preview-notice">Only the first 200 checks and 200 omissions are shown.</p>}
    {output && <details className="preview-individual" key={row.row}>
      <summary>View Beacon record</summary>
      <InspectedObject name="Beacon record" value={output}/>
    </details>}
    <div className="preview-route preview-route-head"><span>Source</span><span>What happened</span><span>Beacon field</span></div>
    {omissions.map(item=><div className="preview-route" key={item.source+'-'+item.target}>
      <code>{item.source}</code><span className="mapping-when">
        {item.excluded ? 'Excluded' : 'Skipped'}<small>{item.note}</small>
      </span><code>{item.target}</code>
    </div>)}
    {checks.map(({source,target,status,reason,kind,example,count},i)=>
      <div key={i} className="preview-route">
        <span><code>{source}</code>{example?.input ?? ''}{example?.inputNote && <small>{example.inputNote}</small>}</span>
        <span data-status={status}>{fieldLabel(status)}{count>1 && ' × '+count}
          <small>{kind==='terminology' && reason.includes('_') ? decisionReason(reason) : reason}</small>
        </span>
        <span><code>{target}</code>{example?.outputNote}
          {example?.output != null && (example.outputNote ? <small>{example.output}</small> : example.output)}
        </span>
      </div>)}
    {!checks.length && !omissions.length && <p>No matching checks for this row.</p>}
  </section>
}
