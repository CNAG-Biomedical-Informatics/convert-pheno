import { ArrowRight, Braces, Database, ListFilter, Search } from 'lucide-react'
import type { Field } from './MappingFields'
import type { Sample } from '../sample'
import type { Rule, Section } from './MappingDiagram'
import { FieldSample } from './MappingSample'
import type { TermSearchRequest } from './TermSearch'

type Props = {
  rule: Rule; section: Section; editable: Field[]; defaults: Field[]; sample?: Sample; disabled: boolean
  onEdit: (field: Field, next: string) => void; onYaml: () => void
  onSearch?: (request: TermSearchRequest)=>void
}

export default function RuleForm({rule, section, editable, defaults, sample, disabled, onEdit, onYaml, onSearch}: Props) {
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
    <header className="mapping-details-title"><span>Write to Beacon</span><h2>{target}</h2></header>
    {sources.map(field => {
      const part = field.parts.slice(rule.path.split('.').length,-1).join('.')
      return <label className="rule-control" key={field.path}><span>{part ? 'Column for ' + part : 'Read from column'}</span>{control(field)}</label>
    })}
    {rule.condition && <p className="rule-condition"><ListFilter/>Only include {rule.sources[0]} when {rule.condition}.</p>}
    {target === 'individuals.id' && <p>{rule.sources.length > 1 ? 'Combine these columns in order: ' + rule.sources.join(' + ') + '.' : 'Use this column as the individual ID.'}</p>}
    {lookups.map(item => {
      const shared = rule.inherited.includes(item)
      const part = item.target.slice(section.target.length)
      const path = rule.path + part
      const fixed = fieldFor(path+'.query')
      const database = fieldFor(path+'.ontology')
      const owner = shared ? section.path+'.defaults'+part : path
      const aliases = (shared ? defaults : editable).filter(field =>
        field.parts.slice(0,-1).join('.') === owner+'.query.aliases')
      return <section className="rule-lookup" key={item.target}>
        <h3><Database/>{item.target.split('.').at(-1)}{shared && <small>Shared setting</small>}</h3>
        {database && <label className="rule-control"><span>Local database</span>{control(database)}</label>}
        <p>{item.detail==='Only if no term is supplied' && 'If no term is supplied, '}{item.detail==='Only if no term is supplied' ? 'search' : 'Search'} <strong>{item.database ? item.database+'.db' : 'the configured database'}</strong> for {item.kind === 'Fixed search text'
          ? <>the same text for every included row{!fixed && <>: <strong>{item.source}</strong></>}</>
          : item.detail === 'Column name' ? 'the column name' : item.detail === 'Field note' ? 'the field note' : <>each label from <strong>{item.source}</strong></>}.</p>
        {fixed && <label className="rule-control"><span>Search text</span>{control(fixed)}</label>}
        {aliases.length > 0 && <div className="rule-aliases">
          <div><span>When the label is</span><span/><span>Search instead for</span></div>
          {aliases.map(alias => <div key={alias.path}><span>{alias.parts.at(-1)}</span><ArrowRight/>{shared ? <span>{alias.value}</span> : control(alias)}</div>)}
          <small>Other labels are searched as written.</small>
        </div>}
        {onSearch && item.database && <button className="inspect-terms" disabled={disabled}
          onClick={()=>onSearch({database:item.database!,query:fixed?.value || (item.kind==='Fixed search text'?item.source:undefined),
            edit:fixed ? {description:'Replace “'+fixed.value+'”', apply:label=>onEdit(fixed,label)} : undefined})}>
          <Search/>Search {item.database}.db now</button>}
      </section>
    })}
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
