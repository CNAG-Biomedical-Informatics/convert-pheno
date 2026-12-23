import { useState } from 'react'
import { ArrowRight, Braces, Database, ListFilter, Search, X } from 'lucide-react'
import type { QueryColumn } from '../mappingEdits'
import type { Field } from './MappingFields'
import type { Sample } from '../sample'
import type { Rule, Section } from './MappingDiagram'
import { FieldSample } from './MappingSample'
import type { TermSearchRequest } from './TermSearch'

type Props = {
  rule: Rule; section: Section; editable: Field[]; defaults: Field[]; sample?: Sample; disabled: boolean
  onEdit: (field: Field, next: string) => void; onYaml: () => void
  onColumn: (path: string, column: QueryColumn) => void
  onSearch?: (request: TermSearchRequest)=>void
  onClose?: ()=>void
}

export default function RuleForm({rule, section, editable, defaults, sample, disabled, onEdit, onColumn, onYaml, onSearch, onClose}: Props) {
  const [problem,setProblem] = useState('')
  const sources = editable.filter(field => field.parts.at(-1) === 'sourceField' && field.parts.at(-2) !== 'aliases')
  const target = section.target.replace('[]','')
  const lookups = [...rule.connections, ...rule.inherited].filter(item => item.database || item.kind.includes('search') || item.kind === 'Search with aliases')
  const fieldFor = (path: string) => editable.find(field => field.path === path)
  function control(field: Field) {
    const props = {disabled, 'aria-label': field.path, value: field.value}
    if (sample && sources.includes(field)) return <select {...props} onChange={event => onEdit(field,event.target.value)}>
      {!sample.fields.includes(field.value) && <option value={field.value}>{field.value} (not in file)</option>}
      {sample.fields.map(name => <option key={name}>{name}</option>)}
    </select>
    if (field.parts.at(-1) === 'ontology' && field.parts.at(-2) !== 'aliases') return <select {...props} onChange={event => onEdit(field,event.target.value)}>
      {['ncit','icd10','ohdsi','cdisc','omim','hpo'].map(id => <option value={id} key={id}>{id}.db</option>)}
    </select>
    return <input {...props} onChange={event => onEdit(field,event.target.value)}/>
  }
  return <aside className="mapping-rule-panel" aria-label="Selected mapping rule">
    <header className="mapping-details-title">
      {onClose && <button aria-label="Close rule details" onClick={onClose}><X/></button>}
      <span>Write to Beacon</span><h2>{target}</h2>
    </header>
    {sources.map(field => {
      const part = field.parts.slice(rule.path.split('.').length,-1).join('.')
      return <label className="rule-control" key={field.path}><span>{part ? 'Column for ' + part : 'Read from column'}</span>{control(field)}</label>
    })}
    {rule.condition && <p className="rule-condition"><ListFilter/>Only include {rule.sources[0]} when {rule.condition}.</p>}
    {[...rule.connections,...rule.inherited].filter(item=>item.kind==='Reviewed term').map(item=>
      <p className="reviewed-value" key={item.target}><strong>{item.target.split('.').at(-1)}</strong>
        {rule.inherited.includes(item) && ' · Shared'}<br/>{item.detail}</p>)}
    {target === 'individuals.id' && <p>{rule.sources.length > 1 ? 'Combine these columns in order: ' + rule.sources.join(' + ') + '.' : 'Use this column as the individual ID.'}</p>}
    {lookups.map(item => {
      const shared = rule.inherited.includes(item)
      const part = item.target.slice(section.target.length)
      const path = rule.path + part
      const byId = item.column === 'id'
      const fixed = fieldFor(path+'.query') || fieldFor(path+'.query.literal')
      const database = fieldFor(path+'.ontology')
      const owner = shared ? section.path+'.defaults'+part : path
      const aliases = (shared ? defaults : editable).filter(field =>
        field.parts.slice(0,-1).join('.') === owner+'.query.aliases')
      return <section className="rule-lookup" key={item.target}>
        <h3><Database/>{item.target.split('.').at(-1)}{shared && <small>Shared setting</small>}</h3>
        {database && <label className="rule-control"><span>Local database</span>{control(database)}</label>}
        {!shared && <label className="rule-control"><span>Match by</span>
          <select disabled={disabled} value={item.column ?? 'label'} onChange={event=>{
            try { onColumn(path,event.target.value as QueryColumn); setProblem('') }
            catch (reason) { setProblem((reason as Error).message) }
          }}><option value="label">Label</option><option value="id">Exact ID</option></select>
        </label>}
        {!!item.reviewed && <p>Use reviewed terms first. Search only for unlisted values.</p>}
        <p>Search <strong>{item.database ? item.database+'.db' : 'the configured database'}</strong> for {item.kind === 'Fixed search text'
          ? <>the same {byId?'ID':'label'} for every included row{!fixed && <>: <strong>{item.source}</strong></>}</>
          : item.detail === 'Column name' ? 'the column name' : item.detail === 'Field note' ? 'the field note' : <>each {byId?'code':'label'} from <strong>{item.source}</strong></>}.
          {byId && ' Use the database label for an exact ID match.'}</p>
        {byId && item.database==='ohdsi' && <small>Include the vocabulary, e.g. SNOMED:195967001.</small>}
        {fixed && <label className="rule-control"><span>{byId?'Identifier':'Search text'}</span>{control(fixed)}</label>}
        {aliases.length > 0 && <div className="rule-aliases">
          <div><span>Source value</span><span/><span>{byId?'Look up ID':'Look up label'}</span></div>
          {aliases.map(alias => <div key={alias.path}><span>{alias.parts.at(-1)}</span><ArrowRight/>{shared ? <span>{alias.value}</span> : control(alias)}</div>)}
          <small>{byId ? 'All aliases and unlisted codes must be IDs.' : 'Other labels are searched as written.'}</small>
        </div>}
        {onSearch && item.database && <button className="inspect-terms" disabled={disabled}
          onClick={()=>onSearch({database:item.database!,column:item.column,query:fixed?.value || (item.kind==='Fixed search text'?item.source:undefined),
            edit:fixed ? {description:'Replace “'+fixed.value+'”', apply:value=>onEdit(fixed,value)} : undefined})}>
          <Search/>Search {item.database}.db now</button>}
      </section>
    })}
    {problem && <p role="alert">{problem}</p>}
    {!!lookups.length && <p className="rule-lookup-note">During conversion, the first lookup uses SQLite. Repeated lookups reuse the result.</p>}
    {sample && rule.sources.length > 0 && <details className="rule-samples" open={!lookups.length}>
      <summary>Values in the input</summary>
      {rule.sources.map(name => <FieldSample key={name} name={name} sample={sample} />)}
    </details>}
    <details className="mapping-rule-yaml"><summary>Show rule in YAML</summary><pre>{rule.yaml}</pre>
      {section.defaultsYaml && <><strong>Shared settings</strong><pre>{section.defaultsYaml}</pre></>}
    </details>
    <button className="rule-yaml-link" onClick={onYaml}><Braces aria-hidden="true"/>Edit in YAML</button>
  </aside>
}
