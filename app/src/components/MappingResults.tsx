import { useState } from 'react'
import { Braces, Database, Search, ListTree, Network, ArrowRightLeft } from 'lucide-react'
import type { MappingTestResult, TerminologyAuditRow } from '../types'
import { ACTIONABLE, actionMetadata, decisionSource } from '../terminology'
import Modal from './Modal'
import DataTable from './DataTable'
import CopyButton from './CopyButton'
import RecordView from './RecordView'
import MappingPreview from './MappingPreview'

type Props = {
  result: MappingTestResult; field?: string; onClose:()=>void; suspended?:boolean
  onInspect: (row: TerminologyAuditRow)=>void
  onColumn: (column: string)=>void
}

export function reviewCount(result: MappingTestResult) {
  return [...ACTIONABLE].reduce((count,action)=>count+(result.audit?.counts[action] || 0),0)
}

export function sampleSummary(result: MappingTestResult) {
  const count = result.individuals.length
  return result.inputRows+(result.inputRows===1?' row':' rows')+' → '+count+(count===1?' individual':' individuals')+(result.truncated?' shown (partial)':'')
}

export default function MappingResults({result,field,onClose,onInspect,onColumn,suspended}: Props) {
  const {audit} = result
  const [view,setView] = useState<'audit'|'output'|'records'|'rows'|'diagram'>(
    !field && result.rowPreviews?.length ? 'rows' : audit?.rows.length ? 'audit' : 'records')
  const [selected,setSelected] = useState(field || '')
  const [review,setReview] = useState(false)
  const fields = [...new Set(audit?.rows.flatMap(row=>row.source_field?[row.source_field]:[]))]
  const entries = (audit?.rows || []).map((row,index)=>({row,index}))
    .filter(({row})=>(!selected || selected===row.source_field) && (!review || ACTIONABLE.has(row.review_action)))
  const json = view==='output' ? JSON.stringify(result.individuals,null,2) : ''
  return <Modal title="Sample results" className="mapping-results" onClose={onClose} suspended={suspended}>
    <p><strong>{sampleSummary(result)}</strong> · Only the mapping to Beacon individuals was tested. No output files saved.</p>
    {!!result.warnings.length && <details className="sample-warnings"><summary>{result.warnings.length} warnings</summary>
      {result.warnings.map((warning,index)=><p key={index}>{warning}</p>)}</details>}
    <div className="sample-results-tools">
      {!!result.rowPreviews?.length && <button aria-pressed={view==='rows'} onClick={()=>setView('rows')}><ArrowRightLeft/>By row</button>}
      <button aria-pressed={view==='audit'} onClick={()=>setView('audit')}><Database/>Terminology</button>
      <button aria-pressed={view==='records'} onClick={()=>setView('records')}><ListTree/>Records</button>
      <button aria-pressed={view==='diagram'} onClick={()=>setView('diagram')}><Network/>Diagram</button>
      <button aria-pressed={view==='output'} onClick={()=>setView('output')}><Braces/>Beacon JSON</button>
      {view==='audit' && <>
        <select value={selected} aria-label="Filter by input column" onChange={event=>setSelected(event.target.value)}>
          <option value="">All columns</option>{fields.map(name=><option key={name}>{name}</option>)}
        </select>
        <label><input type="checkbox" checked={review} onChange={event=>setReview(event.target.checked)}/>Needs review ({reviewCount(result)} total)</label>
      </>}
      {view==='output' && <CopyButton text={json} label="Copy sample JSON"/>}
    </div>
    {result.truncated && view!=='audit' && <p className="sample-warnings">Only complete individuals from the first 256 KiB are shown. Run a full conversion to see the rest.</p>}
    {view==='rows' ? <MappingPreview result={result}/> : view==='records' || view==='diagram' ?
      <RecordView records={result.individuals} diagram={view==='diagram'}/> : view==='output' ? <>
      <pre>{json}</pre>
    </> : <>
      {audit?.truncated && <p className="sample-warnings">Showing {audit.previewRows} of {audit.totalDecisions} decisions (up to {audit.previewLimitPerAction} per category). Enable the audit on a full run to see all of them.</p>}
      <DataTable label="Sample terminology decisions" rows={entries} filter={JSON.stringify([selected,review])}
        empty={selected || review ? 'No matching decisions in this preview.' : 'No terminology decisions recorded for these rows.'}
        columns={[
          {label:'Row',value:item=>item.row.row},
          {label:'Column',value:item=>item.row.source_field},
          {label:'Value / label',value:item=>item.row.source_label ?? item.row.source_value},
          {label:'Query',value:item=>item.row.lookup_query},
          {label:'Beacon output',value:item=>item.row.converted_term_label},
          {label:'Result from',value:item=>decisionSource(item.row)},
          {label:'Action',value:item=>actionMetadata(item.row.review_action).shortLabel},
        ]}
        renderRow={({row,index})=><tr key={index}>
          <td>{row.row}</td>
          <td>{row.source_field && <button className="cell-link" title="View this column in the mapping" onClick={()=>onColumn(row.source_field!)}>{row.source_field}</button>}</td>
          <td>{row.source_value ?? 'None'}{row.source_label != null && row.source_label !== row.source_value && <small>{row.source_label}</small>}</td>
          <td>{row.lookup_query || 'No query'}{row.ontology && <button className="cell-link" onClick={()=>onInspect(row)} title="Inspect this database">
            <Search/>{row.ontology}.db</button>}</td>
          <td>{row.converted_term_label || 'None'}<small>{row.converted_term_id}</small></td>
          <td>{decisionSource(row)}<small>{row.lookup_resolution && String(row.lookup_resolution).replaceAll('_',' ')}</small></td>
          <td><span className={'audit-action audit-action-'+row.review_action} title={actionMetadata(row.review_action).description}>{actionMetadata(row.review_action).shortLabel}</span></td>
        </tr>}/>
      <small>SQLite means the local database was queried. Cache means the engine reused a previous result. Select a database to search it yourself.</small>
    </>}
  </Modal>
}
