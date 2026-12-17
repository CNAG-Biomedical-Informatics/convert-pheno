import { useId, useState } from 'react'
import { isMap, isNode, isScalar, isSeq, parseDocument } from 'yaml'
import { Database, FileInput, Search } from 'lucide-react'
import { whenText } from '../mappingColumns'
import { changeQueryColumn, type QueryColumn } from '../mappingEdits'
import RuleForm from './RuleForm'
import type {TermSearchRequest} from './TermSearch'
import { ActionLabel, actionFor } from './MappingAction'
import { mappingFields, replaceMappingField } from './MappingFields'
import MappingGraph from './MappingGraph'
import { FieldSample, MappingCoverage } from './MappingSample'
import type { Sample } from '../sample'

type Connection = {
  source: string; target: string; kind: string; detail?: string; database?: string
  column?: QueryColumn; reviewed?: number
}
export type Rule = { path: string; sources: string[]; summary: string; yaml: string; connections: Connection[]; inherited: Connection[]; condition: string }
export type Section = { path: string; target: string; rules: Rule[]; defaults: boolean; defaultsYaml: string }

// Describe explicit selectors only. The core engine remains responsible for evaluating
// conditions, inherited defaults and terminology queries against actual records.
function connectionsFor(node: unknown, target: string, database: string, source?: string): Connection[] {
  const connections: Connection[] = []
  function walk(value: unknown, destination: string, inherited = 'Rule source', root = false) {
    if (!isMap(value)) return
    const source = value.get('sourceField')
    const selected = typeof source === 'string' ? source : inherited
    const terms = value.get('terms', true)
    if (value.has('term') || (isMap(terms) && !value.has('query'))) {
      connections.push({source:selected, target:destination, kind:'Fixed value',
        detail:isMap(terms) ? 'Reviewed terms by value' : 'One fixed term'})
      return
    }
    const query: unknown = value.get('query', true)
    if (query) {
      const from = isMap(query) ? query.get('from') : undefined
      const literal = isScalar(query) ? query.value : isMap(query) ? query.get('literal') : undefined
      const aliases = isMap(query) ? query.get('aliases', true) : undefined
      const byId = isMap(query) && query.get('column') === 'id'
      connections.push({ source: literal !== undefined ? String(literal) : selected, target: destination,
        kind: literal !== undefined ? 'Fixed search text' : isMap(aliases) ? 'Search with aliases' : 'Terminology search',
        database: String(value.get('ontology') || database),
        ...(byId ? {column:'id'} : {}),
        ...(isMap(terms) ? {reviewed:terms.items.length} : {}),
        detail: literal !== undefined ? 'Same text for every row' : from === 'field' ? 'Column name' : from === 'fieldNote' ? 'Field note' : byId ? 'Source code' : 'Source label' })
      return
    }
    if (value.has('literal')) {
      connections.push({ source: String(value.get('literal')), target: destination, kind: 'Fixed value' }); return
    }
    const fields = value.get('sourceFields', true)
    if (isSeq(fields)) {
      connections.push({ source: fields.items.filter(isScalar).map(item => String(item.value)).join(' + '), target: destination, kind: 'Multiple source fields' })
    }
    const controls = new Set(['sourceField', 'sourceFields', 'when', 'optional', 'defaults', 'primaryKey', 'separator', 'missingValue', 'ontology'])
    let nested = false
    for (const pair of value.items) {
      if (!isScalar(pair.key) || controls.has(String(pair.key.value))) continue
      if (isMap(pair.value)) { nested = true; walk(pair.value, `${destination}.${pair.key.value}`, selected) }
    }
    if (typeof source === 'string' && !nested && !isSeq(fields)) connections.push({ source: selected, target: destination, kind: root ? 'Field mapping' : 'Source value' })
  }
  walk(node, target, source, true)
  return connections
}

export function mappingDiagram(text: string): Section[] {
  const doc = parseDocument(text)
  if (doc.errors.length || doc.get('mappingVersion') !== 2) return []
  const beacon = doc.get('beacon', true)
  if (!isMap(beacon)) return []
  const sections: Section[] = []
  for (const entity of beacon.items) {
    if (!isScalar(entity.key) || !isMap(entity.value)) continue
    for (const section of entity.value.items) {
      if (!isScalar(section.key) || !isMap(section.value)) continue
      const path = `beacon.${entity.key.value}.${section.key.value}`
      const list = section.value.get('rules', true)
      const target = `${entity.key.value}.${section.key.value === 'measures' ? 'measurements' : section.key.value}${isSeq(list) ? '[]' : ''}`
      const defaultsNode = section.value.get('defaults', true)
      const nodes = isSeq(list) ? list.items : [section.value]
      const rules = nodes.map((node, index): Rule => {
        const sources = new Set<string>()
        let aliases = false, query = false, condition = false
        function walk(value: unknown) {
          if (isMap(value)) for (const pair of value.items) {
            if (!isScalar(pair.key)) continue
            const key = pair.key.value
            if (key === 'sourceField' && isScalar(pair.value)) sources.add(String(pair.value.value))
            if (key === 'sourceFields' && isSeq(pair.value)) pair.value.items.forEach(item => {
              if (isScalar(item)) sources.add(String(item.value))
            })
            if (key === 'aliases') { aliases = true; continue }
            if (key === 'query') query = true
            if (key === 'when') condition = true
            walk(pair.value)
          }
          else if (isSeq(value)) value.items.forEach(walk)
        }
        walk(node)
        const summary = [condition && 'Conditional rule', aliases ? 'Search with aliases' : query && 'Terminology search'].filter(Boolean).join(' · ') || 'Field mapping'
        const database = String(doc.getIn(['defaults','ontology']) || '')
        const inherited = connectionsFor(defaultsNode,target,database,[...sources][0])
          .filter(item => isMap(node) && !node.has(item.target.slice(target.length+1).split('.')[0]))
        return {
          path: isSeq(list) ? `${path}.rules.${index + 1}` : path,
          sources: [...sources], summary, inherited,
          connections: connectionsFor(node, target, database),
          condition: isMap(node) && node.has('when') ? whenText(node.get('when', true)?.toJSON()) || '' : '',
          yaml: isNode(node) && node.range ? text.slice(node.range[0], node.range[1]) : 'See YAML for this rule.',
        }
      })
      sections.push({ path, target, rules, defaults: section.value.has('defaults'), defaultsYaml: isNode(defaultsNode) && defaultsNode.range ? text.slice(defaultsNode.range[0], defaultsNode.range[1]) : '' })
    }
  }
  return sections
}

function Arrow() {
  const id = useId().replaceAll(':', '')
  return <svg className="mapping-arrow" viewBox="0 0 80 24" aria-hidden="true">
    <defs><marker id={id} markerWidth="7" markerHeight="7" refX="6" refY="3.5" orient="auto"><path d="M0 0 L7 3.5 L0 7" fill="currentColor" /></marker></defs>
    <path d="M0 12 H72" fill="none" stroke="currentColor" strokeWidth="2" markerEnd={`url(#${id})`} />
  </svg>
}

export default function MappingDiagram({ value, disabled, onChange, onYaml, sample, initialField, onField, onSearch }: {
  value: string; disabled: boolean; onChange: (text: string) => void; onYaml: () => void
  sample?: Sample; initialField?: string; onField?: (column: string) => void
  onSearch?: (request: TermSearchRequest) => void
}) {
  const [sectionPath, setSectionPath] = useState('')
  const [browse, setBrowse] = useState<'source' | 'destination' | 'all'>(initialField ? 'source' : 'all')
  const [sourceField, setSourceField] = useState(initialField || '')
  const [rulePath, setRulePath] = useState('')
  const [filter, setFilter] = useState('')
  const [searchOpen, setSearchOpen] = useState(false)
  const [selectedOnly, setSelectedOnly] = useState(false)
  const [overview, setOverview] = useState<'table' | 'diagram'>('table')
  const sections = mappingDiagram(value)
  const section = sections.find(item => item.path === sectionPath) || sections[0]
  const { fields, references, problem } = mappingFields(value)
  const columns = sample?.note ? undefined : sample
  const sourceFields = [...new Set([...(columns?.fields || []), ...references])].sort((a, b) => a.localeCompare(b))
  const source = sourceFields.includes(sourceField) ? sourceField : sourceFields[0]
  const entries = sections.flatMap(owner => owner.rules.map(item => ({ owner, item })))
  const matchingEntries = entries.filter(({owner, item}) =>
    (browse === 'all' || (browse === 'source' ? item.sources.includes(source) : owner === section)) &&
    `${item.sources.join(' ')} ${item.connections.map(connection => `${connection.source} ${connection.target} ${connection.kind}`).join(' ')}`.toLowerCase().includes(filter.toLowerCase()))
  const matching = matchingEntries.map(entry => entry.item)
  const rule = matching.find(item => item.path === rulePath) || matching[0]
  const ruleSection = matchingEntries.find(entry => entry.item === rule)?.owner
  const editable = rule ? fields.filter(field => field.path.startsWith(`${rule.path}.`)) : []
  function chooseField(name: string) {
    setBrowse('source'); setSourceField(name); setRulePath(''); setFilter(''); setSelectedOnly(false)
    onField?.(name)
  }
  const overviewGroups = new Map<string, typeof entries>()
  for (const entry of matchingEntries.filter(({item}) => !selectedOnly || item === rule)) {
    const key = entry.item.sources[0] || 'No explicit source field'
    overviewGroups.set(key, [...(overviewGroups.get(key) || []), entry])
  }
  return <div className={onField ? 'mapping-visual rule-details' : 'mapping-visual'}>
    {!onField && !problem && sample && <MappingCoverage sample={sample} references={references} onSelect={chooseField} />}
    {!section ? <p role="status">{problem || 'This view currently supports Beacon mappings. Use YAML for other mappings.'}</p> : <>
      {onField ? <div className="rule-chooser">
        <select aria-label="Browse rules" value={browse} onChange={event=>{
          setBrowse(event.target.value as typeof browse); setRulePath(''); setFilter(''); setSelectedOnly(false)
        }}>
          <option value="source">Input column</option><option value="destination">Beacon field</option><option value="all">Whole mapping</option>
        </select>
        {browse === 'source' && <select aria-label="Source field" value={source || ''} onChange={event=>chooseField(event.target.value)}>
          {sourceFields.map(field=><option key={field}>{field}</option>)}
        </select>}
        {browse === 'destination' && <select aria-label="Mapping section" value={section.path} onChange={event=>{setSectionPath(event.target.value); setRulePath('')}}>
          {sections.map(item=><option key={item.path} value={item.path}>{item.target}</option>)}
        </select>}
        {browse === 'all' && <div className="mapping-actions" aria-label="Overview display">
          <button aria-pressed={overview==='table'} onClick={()=>setOverview('table')}>Table</button>
          <button aria-pressed={overview==='diagram'} onClick={()=>setOverview('diagram')}>Diagram</button>
        </div>}
        <small>Editing a rule does not query SQLite.</small>
      </div> : <>
      <div className="mapping-browse-modes" role="group" aria-label="Browse mappings">
        {([{id: 'all', label: 'All mappings'}, {id: 'source', label: 'By source field'}, {id: 'destination', label: 'By Beacon destination'}] as const).map(mode => <button key={mode.id} aria-pressed={browse === mode.id} onClick={() => { setBrowse(mode.id); setRulePath(''); setFilter(''); setSelectedOnly(false) }}>{mode.label}</button>)}
      </div>
      <div className="mapping-browser-bar">
      {browse === 'source' ? <label className="mapping-section-picker">Source field<select value={source || ''} onChange={event => chooseField(event.target.value)}>
        {sourceFields.map(field => <option key={field} value={field}>{field} ({entries.filter(entry => entry.item.sources.includes(field)).length} rules)</option>)}
      </select></label> : browse === 'destination' ? <label className="mapping-section-picker">Mapping section<select value={section.path} onChange={event => { setSectionPath(event.target.value); setRulePath(''); setFilter('') }}>
        {sections.map(item => <option key={item.path} value={item.path}>{item.target} ({item.rules.length} {item.rules.length === 1 ? 'rule' : 'rules'})</option>)}
      </select></label> : <p className="muted">All rules, grouped by their first source field. Select a connection to edit its rule.</p>}</div>
      <details className="mapping-guide"><summary>How to read this mapping</summary>
        <p>Arrows describe the mapping, not converted records. Source browsing includes columns from the selected table and fields named in the mapping. Use destination browsing for rules without source fields.</p>
        <div className="mapping-action-legend" aria-label="Mapping action colors">{(['read', 'search', 'query', 'fixed'] as const).map(action => <ActionLabel key={action} action={action} />)}</div>
      </details>
      <div className="mapping-visual-tools"><button aria-label={searchOpen ? 'Close mapping search' : 'Search mappings'} aria-expanded={searchOpen} onClick={() => { setSearchOpen(!searchOpen); setFilter('') }}><Search aria-hidden="true" /></button>
        {searchOpen && <label>Find source or destination<input autoFocus type="search" value={filter} onChange={event => setFilter(event.target.value)} /></label>}
        <label><input type="checkbox" checked={selectedOnly} onChange={event => setSelectedOnly(event.target.checked)} />Show only this rule</label></div>
      {browse === 'all' && <div className="mapping-actions" aria-label="Overview display"><button aria-pressed={overview === 'table'} onClick={() => setOverview('table')}>Table</button><button aria-pressed={overview === 'diagram'} onClick={() => setOverview('diagram')}>Diagram</button></div>}
      {ruleSection?.defaults && <p className="muted">The selected rule also uses shared defaults. Inspect them in Rule details; they are not expanded into these arrows.</p>}
      </>}
      <div className="mapping-visual-layout">
        <div className="mapping-canvas" aria-label="Mapping connections">
          <header className="mapping-canvas-title"><div><small>{browse === 'all' ? 'OVERVIEW' : browse === 'source' ? 'SOURCE FIELD' : 'DESTINATION'}</small><h2>{browse === 'all' ? 'All mappings' : browse === 'source' ? source || 'No source fields' : section.target}</h2></div><span>{matching.length} {matching.length === 1 ? 'rule' : 'rules'}</span></header>
          {browse !== 'all' && <div className="mapping-flow-heading"><span>Read from</span><span>Action</span><span>Write to Beacon</span></div>}
          {!matching.length && (browse === 'source' && source && !filter ? <>
            {columns && <FieldSample name={source} sample={columns} />}
            <p>{references.has(source) ? 'This field appears in the mapping outside an explicit rule, for example in record settings or shared defaults.' : 'No rule references this column. Select a destination to change an existing rule, or add a new rule in YAML.'}</p>
            <button onClick={onYaml}>Edit in YAML</button>
          </> : <p>No connections match this selection.</p>)}
          {browse === 'all' && overview === 'diagram' ? <MappingGraph groups={sections.map(owner => ({...owner, rules: matchingEntries.filter(entry => entry.owner === owner && (!selectedOnly || entry.item === rule)).map(entry => entry.item)})).filter(owner => owner.rules.length)} selected={rule?.path} onSelect={setRulePath} /> : browse === 'all' ? [...overviewGroups].map(([field, group]) => <details key={field} className="mapping-overview-group" open>
            <summary><FileInput aria-hidden="true" /><strong>{field}</strong><span>{group.length} {group.length === 1 ? 'rule' : 'rules'}</span></summary>
            {group.flatMap(({owner, item}) => (item.connections.length ? item.connections : [{source: 'See full rule YAML', target: owner.target, kind: 'Complex mapping'}]).map((connection, index) =>
              <button key={`${item.path}-${index}`} className="mapping-overview-row" aria-pressed={rule?.path === item.path} onClick={() => setRulePath(item.path)} aria-label={`Edit mapping: ${connection.source} to ${connection.target}`}>
                <code>{connection.source}</code><ActionLabel action={actionFor(connection.kind)} /><span className="mapping-overview-target">{connection.target}</span>
              </button>))}
          </details>) : matchingEntries.filter(({item}) => !selectedOnly || item === rule).map(({owner, item}) => <div className="mapping-rule-connections" key={item.path}>
          <p className="mapping-rule-caption"><span className="mapping-rule-number">{owner.rules.indexOf(item) + 1}</span>{owner.target}{item.condition && <span className="mapping-condition-badge">Has condition</span>}</p>
          {(item.connections.length ? item.connections : [{ source: 'See full rule YAML', target: owner.target, kind: 'Complex mapping' }]).map((connection, index) => <button key={index} className="mapping-flow" aria-pressed={rule?.path === item.path} onClick={() => setRulePath(item.path)} aria-label={`Inspect rule ${owner.rules.indexOf(item) + 1}: ${connection.source} to ${connection.target}`}>
            <span className="mapping-node mapping-source"><FileInput aria-hidden="true" /><span><code>{connection.source}</code></span></span>
            <Arrow />
            <span className={`mapping-node mapping-transform mapping-action-${actionFor(connection.kind)}`}><span>
              <ActionLabel action={actionFor(connection.kind)} description={connection.database ? 'Search '+connection.database+'.db'+(connection.column==='id' ? ' by ID' : '') : undefined}/>
              {connection.detail && <small>{connection.detail}{connection.kind === 'Search with aliases' && ' or alias'}</small>}
              {connection.kind === 'Multiple source fields' && <small>Combine values</small>}
            </span></span>
            <Arrow />
            <span className="mapping-node mapping-target"><Database aria-hidden="true" /><span><small>{connection.target.split('.')[0]}</small>{connection.target.split('.').slice(1).join('.')}</span></span>
          </button>)}</div>)}
        </div>
        {rule && ruleSection && <RuleForm key={rule.path} rule={rule} section={ruleSection} sample={columns} editable={editable}
          defaults={fields.filter(field => field.path.startsWith(ruleSection.path+'.defaults.'))}
          onColumn={(path,column) => {
            // Rule paths use 1-based positions for display, YAML sequences use 0-based indexes.
            const parts = path.split('.').map((part,i,all) => all[i-1] === 'rules' ? Number(part)-1 : part)
            onChange(changeQueryColumn(value,[...parts,'query'],column))
          }}
          disabled={disabled} onYaml={onYaml} onSearch={onSearch} onEdit={(field,next) => {
            if (browse === 'source' && field.path.endsWith('.sourceField') && field.value === source) chooseField(next)
            onChange(replaceMappingField(value,field,next))
          }}/>}
      </div>
    </>}
  </div>
}
