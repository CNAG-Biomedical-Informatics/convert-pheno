import { useEffect, useRef, useState } from 'react'
import { ArrowRight, ArrowRightLeft, Braces, Check, ChevronDown, Columns3, Combine, Database, FilePlus2, GitBranch, ListFilter, Search, Table2, X } from 'lucide-react'
import { changeColumn, columnTracks, type ColumnTrack, type Link } from '../mappingColumns'
import { assignColumn, starterMapping, type QueryColumn, type TableSource } from '../mappingEdits'
import { profileField, type Sample } from '../sample'
import { ACTIONABLE } from '../terminology'
import type { MappingTestResult, TerminologyAuditRow } from '../types'

type Props = {
  beaconVersion?: string
  source: TableSource; sample: Sample; value: string; initialField?: string; disabled: boolean
  onChange: (text: string) => void; onYaml: () => void; onDetails: () => void; onSelect: (column: string) => void
  result?: MappingTestResult; onResults: (field: string)=>void
}

function StartMapping({source, sample, onChange, beaconVersion}: Props) {
  const [project,setProject] = useState('')
  const [id,setId] = useState('')
  const [sex,setSex] = useState('')
  const [visit,setVisit] = useState('')
  const columns = sample.fields.map(field => <option key={field}>{field}</option>)
  return <form className="start-mapping" onSubmit={event => {
    event.preventDefault()
    onChange(starterMapping(source,project,id,sex,visit,beaconVersion))
  }}>
    <FilePlus2 aria-hidden="true"/>
    <h2>Start with two columns</h2>
    <p>Choose the columns for the individual ID and sex. You can connect more columns after creating the mapping.</p>
    <label>Project ID<input required value={project} placeholder="Study name or code" onChange={event => setProject(event.target.value)}/></label>
    <label>Individual ID<select value={id} onChange={event => setId(event.target.value)}><option value="">Choose a column</option>{columns}</select></label>
    <label>Sex<select value={sex} onChange={event => setSex(event.target.value)}><option value="">Choose a column</option>{columns}</select></label>
    <label>Visit ID (optional)<select value={visit} onChange={event => setVisit(event.target.value)}><option value="">No visit column</option>{columns}</select></label>
    {visit && <p>Each record ID will combine the individual and visit IDs.</p>}
    <p>Sex labels will be looked up in NCIT. Check the results before using the output.</p>
    {new Set([id,sex,visit].filter(Boolean)).size < [id,sex,visit].filter(Boolean).length
      ? <p role="alert">Choose different columns.</p>
      : <button className="primary" disabled={!project.trim() || !id || !sex}><FilePlus2 aria-hidden="true"/>Create draft</button>}
  </form>
}

function destination(link: Link) {
  if (link.kind === 'record') return link.target === 'records.visitId' ? 'Visit ID' : 'Baseline'
  if (link.kind === 'identifier') return 'Individual ID'
  return link.target.replace(/^individuals\./,'')
}

function via(link: Link) {
  if (link.kind === 'record') return 'Group records'
  if (link.kind === 'identifier') return link.also.length ? 'Combine columns' : 'Use as ID'
  if (link.kind === 'term') {
    const lookup = link.lookups[0]
    if (!lookup) return link.assignments.length === 1 && link.assignments[0].kind === 'term' ? 'Fixed term' : 'Reviewed terms'
    if (link.assignments.length) return 'Terms + lookup'
    if (link.lookups.length > 1) return 'Multiple terms'
    if (lookup.column === 'id') return lookup.ontology ? 'ID in '+lookup.ontology+'.db' : 'Exact ID'
    return lookup.ontology ? 'Search '+lookup.ontology+'.db' : 'Database lookup'
  }
  return 'Read value'
}

function Cable() {
  return <svg className="patch-cable" width="100%" height="12" aria-hidden="true">
    <line x1="2" x2="100%" y1="6" y2="6" stroke="currentColor" strokeWidth="1.5" />
    <circle cx="4" cy="6" r="3" fill="currentColor" />
    <path d="M1 1l5 5-5 5" transform="translate(-8 0)" style={{transformOrigin:'right',transform:'translateX(calc(100% - 8px))'}} fill="none" stroke="currentColor" strokeWidth="1.7" />
  </svg>
}

function ColumnLane({track,selected,choose,review}: {track: ColumnTrack; selected:boolean; choose:()=>void; review:boolean}) {
  const link = track.links[0]
  const kind = !track.present ? 'missing' : link?.kind || 'unused'
  return <button className="column-lane" data-kind={kind} aria-pressed={selected}
    aria-label={'Inspect column '+track.name} onClick={choose}>
    <span className="track-source" title={track.name}>{track.name}</span>
    <span className="track-middle">
      <Cable/>
      <span className="track-effect">{!track.present ? <><ListFilter/>Not in file</> : !link ? 'No rule'
        : <>{link.lookups.length ? <Search/> : link.assignments.length ? <Check/> : link.kind === 'identifier' ? <Combine/> : <ArrowRight/>}{via(link)}</>}</span>
      <Cable/>
    </span>
    <span className="track-target"><span title={link?.target}>{link ? destination(link) : 'Connect a field'}</span>
      {review && <small className="track-review">Review</small>}
      {track.links.length > 1 && <small>+{track.links.length-1}</small>}</span>
    <ChevronDown className="track-end"/>
  </button>
}

function ConnectField({onConnect,disabled}: {onConnect:(property:string,ontology:string,column:QueryColumn)=>void;disabled:boolean}) {
  const [property,setProperty] = useState('')
  const [ontology,setOntology] = useState('ncit')
  const [column,setColumn] = useState<QueryColumn>('label')
  return <div className="connect-field">
    <label>Beacon field<select disabled={disabled} value={property} onChange={event => {
      setProperty(event.target.value)
      setOntology(event.target.value === 'phenotypicFeatures' ? 'hpo' : 'ncit')
    }}>
      <option value="">Choose a destination</option>
      <option value="ethnicity">ethnicity</option>
      <option value="geographicOrigin">geographicOrigin</option>
      <option value="diseases">diseases · diseaseCode</option>
      <option value="phenotypicFeatures">phenotypicFeatures · featureType</option>
    </select></label>
    <details className="lookup-settings">
    <summary>Terminology settings · {ontology.toUpperCase()} by {column === 'id' ? 'exact ID' : 'label'}</summary>
    <label>Database<select disabled={disabled} value={ontology} onChange={event=>setOntology(event.target.value)}>
      {['ncit','hpo','icd10','cdisc'].map(id=><option key={id} value={id}>{id.toUpperCase()}</option>)}
    </select></label>
    <label>Match by<select disabled={disabled} value={column} onChange={event=>setColumn(event.target.value as QueryColumn)}>
      <option value="label">Label</option><option value="id">Exact ID</option>
    </select></label>
    </details>
    <button className="primary" disabled={disabled || !property} onClick={()=>onConnect(property,ontology,column)}><GitBranch/>Connect</button>
  </div>
}

function LinkDetails({track, sample, value, disabled, onYaml, onDetails, onSelect, change, decisions, onResults}: Props & {
  track: ColumnTrack; change: (edit:()=>string,next:string)=>void; decisions: TerminologyAuditRow[]
}) {
  const [index,setIndex] = useState(0)
  const [editing,setEditing] = useState(false)
  const link = track.links[index] || track.links[0]
  const profile = profileField(sample.rows,track.name)
  const example = decisions[0]
  const select = (name:string) => {
    if (name && name !== track.name) change(()=>changeColumn(value,link,name),name)
    setEditing(false)
  }
  return <div className="mapping-dock" aria-label="Selected column">
    <section>
      <h3><Table2/>{track.name}</h3>
      {track.present ? <>
        <small>{sample.rows.length} preview rows · {profile.distinct} distinct · {profile.missing} empty</small>
        <div className="sample-clips">{profile.values.slice(0,12).map(({value,count})=>
          <span key={value} title={value}>{value.slice(0,60)}{value.length>60 && '...'} <b>{count}</b></span>)}</div>
        {example && <>
          <div className="mapped-example" aria-label="Sample conversion">
            <span>{example.source_value ?? example.source_label ?? 'No value'}</span>
            <ArrowRight aria-hidden="true"/>
            <span>{example.converted_term_label || 'No label'} <code>{example.converted_term_id}</code></span>
          </div>
          <button onClick={()=>onResults(track.name)}><Database/>View sample results for {track.name}</button>
        </>}
      </> : <p className="missing-field">This column is not in the file. Check its name or choose another column.</p>}
    </section>
    <section>
      {track.links.length > 1 ? <label className="destination-picker">Used by<select value={index} onChange={event=>{setIndex(Number(event.target.value));setEditing(false)}}>
        {track.links.map((item,i)=><option key={i} value={i}>{i+1}. {destination(item)}</option>)}
      </select></label> : <h3><GitBranch/>{link ? destination(link) : 'No mapping for this column'}</h3>}
      {link && <>
        {link.kind === 'identifier' && <p>{link.also.length ? 'Combined with '+link.also.join(', ')+' to form the individual ID.' : 'Used as the individual ID.'}</p>}
        {link.kind === 'record' && <p>Used in the record settings, not as a separate Beacon field.</p>}
        {link.condition && <p>Only when {link.condition}.</p>}
        {link.optional && <p>Optional column.</p>}
        {(link.assignments.length > 0 || link.lookups.length > 0) && <details className="lookup-settings" key={index}>
        <summary>Terminology settings · {via(link)}</summary>
        {link.assignments.map(item=><div key={JSON.stringify(item.path)} className="mapping-lookup">
          <Check/><span>{item.target.split('.').at(-1)}: {item.kind === 'term'
            ? 'use the same term for every matching row'
            : 'use the saved ID and label for each listed value'}</span>
        </div>)}
        {link.lookups.map(query=><div key={JSON.stringify(query.path)} className="mapping-lookup">
          <Database/><span>{query.target.split('.').at(-1)}: {query.reviewed.length > 0 && 'for unlisted values, '}search {query.ontology ? query.ontology+'.db' : 'the local database'}{query.column==='id' && ' by exact ID'} for {query.literal ? '“'+query.literal+'”' : query.from === 'field' ? 'the column name' : query.from === 'fieldNote' ? 'the field note' : query.column==='id' ? 'each code' : 'each source label'}{Object.keys(query.aliases).length>0 && ' or its alias'}{query.shared && ' · shared rule'}</span>
        </div>)}
        </details>}
        {!editing && track.present ? <button className="change-source" disabled={disabled} onClick={()=>setEditing(true)}><ArrowRightLeft/>Change source</button>
        : <label className="change-column">Read from<select disabled={disabled} value={track.name} onChange={event=>select(event.target.value)}>
          {!track.present && <option value={track.name}>Choose a column</option>}
          {sample.fields.map(name=><option key={name}>{name}</option>)}
        </select></label>}
      </>}
      {!link && <ConnectField disabled={disabled} onConnect={(property,ontology,column)=>change(()=>assignColumn(value,track.name,property,ontology,column),track.name)}/>}
      {link && link.kind !== 'record' ? <button className="go-yaml" onClick={()=>{onSelect(track.name);onDetails()}}><GitBranch/>Rule details</button> : <button className="go-yaml" onClick={onYaml}><Braces/>Edit in YAML</button>}
    </section>
  </div>
}

export default function ColumnMapper(props: Props) {
  const {value,sample,initialField,onChange,onYaml,onSelect} = props
  const [name,setName] = useState(initialField)
  const [filter,setFilter] = useState('all')
  const [search,setSearch] = useState('')
  const [error,setError] = useState('')
  const [find,setFind] = useState(false)
  const scroll = useRef<HTMLDivElement>(null)
  useEffect(()=>{
    scroll.current?.querySelector('[aria-pressed=true]')?.scrollIntoView?.({block:'nearest'})
  },[name,filter])
  useEffect(()=>{
    if (initialField) setName(initialField)
  },[initialField])
  if (sample.note || !sample.fields.length) return <p className="preview-notice">{sample.note || 'No input columns found.'} <button onClick={onYaml}>Open YAML</button></p>
  if (!value.trim()) return <StartMapping {...props}/>
  let rows: ColumnTrack[]
  try { rows = columnTracks(value,sample.fields) }
  catch { return <p className="preview-notice">This mapping needs the YAML editor. <button onClick={onYaml}>Open YAML</button></p> }
  const decisions = new Map<string,TerminologyAuditRow[]>()
  const review = new Set<string>()
  for (const row of props.result?.audit?.rows || []) {
    if (!row.source_field) continue
    const list = decisions.get(row.source_field) || []
    list.push(row)
    decisions.set(row.source_field,list)
    if (ACTIONABLE.has(row.review_action)) review.add(row.source_field)
  }
  const filters = [
    {id:'all', title:'All columns', rows},
    {id:'unused', title:'No rule', rows:rows.filter(row=>!row.populated)},
    {id:'missing', title:'Not in file', rows:rows.filter(row=>!row.present)},
    ...(props.result ? [{id:'review',title:'Needs review',rows:rows.filter(row=>review.has(row.name))}] : []),
  ]
  const current = filters.find(item=>item.id===filter) || filters[0]
  const visible = current.rows.filter(item => item.name.toLowerCase().includes(search.trim().toLowerCase()))
  const active = visible.find(item=>item.name === name) || visible[0]
  function change(edit:()=>string,next:string) {
    try {
      const after = edit()
      onChange(after); setName(next); onSelect(next); setFilter('all'); setSearch(''); setError('')
    } catch (reason) { setError((reason as Error).message) }
  }
  return <div className="mapping-mixer">
    <div className="mixer-filter">
      {filters.map(item=><button key={item.id} aria-pressed={current===item} onClick={()=>{setFilter(item.id);setError('')}}>{item.title}<b>{item.rows.length}</b></button>)}
      <div className="mixer-find">
        {find && <input autoFocus type="search" value={search} aria-label="Find input column" placeholder="Column name" onChange={event=>setSearch(event.target.value)}/>}
        <button aria-label={find?'Close column search':'Find column'} onClick={()=>{setFind(!find);setSearch('')}}>{find?<X/>:<Search/>}</button>
      </div>
    </div>
    <div ref={scroll} className="mapping-patchbay" role="group" aria-label="Input columns and destinations">
      <div className="track-header"><span><Columns3/>Input column</span><span>During conversion</span><span>Beacon field or record setting</span></div>
      {visible.slice(0,500).map(track=><ColumnLane track={track} key={track.name} selected={active===track} review={review.has(track.name)} choose={()=>{setName(track.name);onSelect(track.name);setError('')}} />)}
      {visible.length>500 && <p>Showing 500 columns. Find a column by name to see more.</p>}
      {!visible.length && <p className="empty-tracks"><Check/> {search?'No matching columns.':current.id==='review'?'No columns flagged in the sample preview.':current.id==='missing'?'All referenced columns are in the file.':'Each column is referenced in the mapping.'}</p>}
    </div>
    {error && <p role="alert" className="preview-notice">{error}</p>}
    {active && <LinkDetails {...props} key={active.name} track={active} decisions={decisions.get(active.name)||[]} change={change}/>}
  </div>
}
