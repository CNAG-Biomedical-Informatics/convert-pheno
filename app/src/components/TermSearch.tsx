import { useEffect, useRef, useState } from 'react'
import { ArrowRight, Database, Search } from 'lucide-react'
import { getResources } from '../api'
import { lookupTerms, type LookupColumn, type LookupMatch, type LookupResults } from '../termLookup'
import type { Resource, Term } from '../types'
import CopyButton from './CopyButton'
import DatabasePicker from './DatabasePicker'
import DataTable from './DataTable'
import PaneHeader from './PaneHeader'

export type TermSearchRequest = {
  database: string; query?: string; column?: LookupColumn
  edit?: {
    description: string
    target?: string
    apply: (value:string)=>void
    saveTerm?: (term:{id:string;label:string})=>void
  }
}

function conceptStatus(term: Term) {
  if (term.concept_id == null) return ''
  if (term.invalid_reason) return 'Inactive'
  if (term.standard_concept === 'S') return 'Standard'
  return term.standard_concept === 'C' ? 'Classification' : 'Non-standard'
}

const statusHints: Record<string,string> = {
  Standard: 'Standard OMOP concept. Check that the domain matches the target field.',
  'Non-standard': 'Source code. Look for its mapping to a standard OMOP concept.',
  Classification: 'Groups related concepts rather than recording a clinical event.',
  Inactive: 'Deleted or replaced in this version of the vocabulary.',
}

export function TerminologyPane({request={database:'all',column:'id'}, onClose, active, backTo}: {
  request?: TermSearchRequest; onClose: ()=>void; active: boolean; backTo?: string
}) {
  const [resources,setResources] = useState<Resource[]>()
  const [selection,setSelection] = useState<string[] | undefined>(
    request.database && request.database !== 'all' ? [request.database] : undefined)
  const [column,setColumn] = useState<LookupColumn>(request.column ?? 'label')
  const [query,setQuery] = useState(request.query || '')
  const [result,setResult] = useState<LookupResults>()
  const input = useRef<HTMLInputElement>(null)
  const [candidate,setCandidate] = useState<{value:string; label?:string}>()
  const [busy,setBusy] = useState(false)
  const [problem,setProblem] = useState('')
  const [resourceError,setResourceError] = useState('')
  useEffect(()=>{
    if (!active) return
    let current = true
    input.current?.focus()
    input.current?.select()
    void getResources().then(items=>{
      if (!current) return
      setResourceError('')
      setResources(items)
    }).catch(()=>{if(current) setResourceError('Could not read the installed databases. Check Resources.')})
    return ()=>{current=false}
  },[active])
  const available = (resources || []).filter(item=>item.installed).map(item=>item.id)
  const unavailable = (resources || []).filter(item=>!item.installed).map(item=>item.id)
  const databases = selection ? available.filter(id=>selection.includes(id)) : available
  const database = databases.length===1 ? databases[0] : undefined
  const edit = database === request.database ? request.edit : undefined
  // The lookup mode in this pane is independent of the mapping rule.
  const useId = request.column === 'id'
  const showConcept = database === 'ohdsi' || result?.rows.some(row=>row.database==='ohdsi')
  function reset() {setProblem('');setCandidate(undefined);setResult(undefined)}
  function chooseDatabases(next?: string[]) {
    setSelection(next)
    if (column==='concept_id' && !(next?.length===1 && next[0]==='ohdsi')) setColumn('id')
    reset()
  }
  async function search() {
    if (busy || !databases.length || !query.trim()) return
    reset();setBusy(true)
    try { setResult(await lookupTerms(databases,column,query.trim())) }
    catch (error) { setProblem((error as Error).message) }
    finally { setBusy(false) }
  }
  return <section className="term-library term-search" aria-label="Terminology search" hidden={!active}>
    <PaneHeader title="Terminology search" onClose={onClose} backTo={backTo}/>
    {request.edit && <div className="term-edit-context">
      <strong>{request.edit.description}</strong>
      {request.edit.target && <><ArrowRight aria-label="maps to"/><code>{request.edit.target}</code></>}
      <span>{edit ? 'Applies to this value in every matching row.' : 'Select only '+request.database+'.db to edit this rule.'}</span>
    </div>}
    <form onSubmit={event=>{event.preventDefault();void search()}}>
      <div className="term-databases">Databases
        <DatabasePicker available={available} unavailable={unavailable} selection={selection} disabled={busy || !resources}
          label="Databases to search" allLabel="All installed databases" onChange={chooseDatabases}/>
      </div>
      <label>Match by<select disabled={busy} value={column} onChange={event=>{setColumn(event.target.value as LookupColumn);reset()}}>
        <option value="id">Exact code</option>
        <option value="label">Label starts with</option>
        {database==='ohdsi' && <option value="concept_id">OMOP concept ID</option>}
      </select></label>
      <label>Search text<input ref={input} type="search" maxLength={256} readOnly={busy} value={query} onChange={event=>{setQuery(event.target.value);reset()}}
        placeholder={column==='label'?'e.g. asthma':column==='id'?'Code or prefix:code':'Numeric ID'}/></label>
      <button className="primary" disabled={!databases.length || !query.trim() || busy}><Search/>{busy?'Searching...':'Search'}</button>
    </form>
    {resources && !databases.length && <p role="alert">{available.length && !selection?.length ? 'Select at least one database.' : 'Database not installed. Check Resources.'}</p>}
    {(problem || resourceError) && <p role="alert">{problem || resourceError}</p>}
    {!result && !busy && available.length>0 && <div className="term-sources">
      <h2>Local databases</h2>
      {resources?.filter(item=>item.installed).map(item=>
        <button type="button" key={item.id} title={'Search only '+item.id+'.db'}
          onClick={()=>{chooseDatabases([item.id]);input.current?.focus()}}>
          <Database aria-hidden="true"/><code>{item.id}.db</code>
          <span>{item.source}</span><small>{item.contentVersion}</small><Search aria-hidden="true"/>
        </button>)}
    </div>}
    {!!result?.failed.length && <p role="alert">Could not search {result.failed.map(id=>id+'.db').join(', ')}.</p>}
    {result && result.searched.length > 0 && <>
      <p role="status">
        {result.rows.length} {result.rows.length===1?'match':'matches'} loaded · {result.searched.length===1 ? result.searched[0]+'.db' : result.searched.length+' databases searched'}
        {!!result.limited.length && <small>First 25 only: {result.limited.map(id=>id+'.db').join(', ')}.</small>}
      </p>
      <DataTable<LookupMatch> label="Local terminology results" rows={result.rows}
        empty={column==='label'?'No matches. Try a shorter label prefix.':'No matches. Check the code and database.'}
        columns={[
          ...(!database ? [{label:'Database',value:(r:LookupMatch)=>r.database+'.db'}] : []),
          {label:'Label',value:r=>r.term.label}, {label:'Code',value:r=>r.term.id},
          ...(showConcept?[
            {label:'OMOP ID',value:(r:LookupMatch)=>r.term.concept_id},
            {label:'Vocabulary',value:(r:LookupMatch)=>r.term.vocabulary_id},
            {label:'Domain',value:(r:LookupMatch)=>r.term.domain_id},
            {label:'Status',value:(r:LookupMatch)=>conceptStatus(r.term)},
          ]:[]),
          ...(edit ? [{label:''}] : []),
        ]}
        renderRow={({database:source,term,index})=><tr key={source+':'+index}>
          {!database && <td><code className="term-database">{source}.db</code></td>}
          <td><span>{term.label}<CopyButton text={term.label} label={'Copy label '+term.label}/></span></td>
          <td><span><code>{term.id}</code><CopyButton text={String(term.id)} label={'Copy code '+term.id}/></span></td>
          {showConcept && <>
            <td>{term.concept_id!=null && <span>{term.concept_id}<CopyButton text={String(term.concept_id)} label={'Copy OMOP concept ID '+term.concept_id}/></span>}</td>
            <td>{term.vocabulary_id}</td>
            <td>{term.domain_id}</td>
            <td title={statusHints[conceptStatus(term)]}>{conceptStatus(term)}</td>
          </>}
          {edit && <td><span>
            <button disabled={useId ? !term.curie : result.rows.filter(other=>other.term.label.toLowerCase()===term.label.toLowerCase()).length>1}
              onClick={()=>setCandidate({value:useId ? term.curie! : term.label})}>{useId?'Use ID':'Use label'}</button>
            {edit.saveTerm && term.curie && <button onClick={()=>setCandidate({value:term.curie!,label:term.label})}>Save term</button>}
          </span></td>}
        </tr>}/>
      {candidate && edit && <div className="term-confirm">
        <p>{edit.description} <ArrowRight/><strong>{candidate.value}{candidate.label && ' · '+candidate.label}</strong></p>
        <small>{candidate.label ? 'Use this ID and label without searching for this value. Other values keep their rules.'
          : useId ? 'Look up this exact ID and read its label from the database.' : 'Search for this label on the next conversion.'}</small>
        <button className="primary" onClick={()=>{
          try {
            if (candidate.label && edit.saveTerm) edit.saveTerm({id:candidate.value,label:candidate.label})
            else edit.apply(candidate.value)
            onClose()
          } catch (error) {setProblem((error as Error).message)}
        }}>Apply to draft</button>
      </div>}
    </>}
  </section>
}
