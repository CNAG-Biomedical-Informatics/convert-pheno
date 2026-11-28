import { useId, useState } from 'react'
import { isMap, isNode, isScalar, isSeq, parseDocument } from 'yaml'
import { Database, FileInput, Braces, Search } from 'lucide-react'
import { ActionLabel, actionFor } from './MappingAction'
import { mappingFields, replaceMappingField } from './MappingFields'
import MappingGraph from './MappingGraph'

type Connection = { source: string; target: string; kind: string; detail?: string }
type Rule = { path: string; sources: string[]; summary: string; yaml: string; connections: Connection[]; condition: string }
type Section = { path: string; target: string; rules: Rule[]; defaults: boolean; defaultsYaml: string }

// Describe explicit selectors only. The core engine remains responsible for evaluating
// conditions, inherited defaults and terminology queries against actual records.
function connectionsFor(node: unknown, target: string): Connection[] {
  const connections: Connection[] = []
  function walk(value: unknown, destination: string, inherited = 'Rule source', root = false) {
    if (!isMap(value)) return
    const source = value.get('sourceField')
    const selected = typeof source === 'string' ? source : inherited
    const query: unknown = value.get('query', true)
    if (query) {
      const from = isMap(query) ? query.get('from') : undefined
      const literal = isScalar(query) ? query.value : isMap(query) ? query.get('literal') : undefined
      const aliases = isMap(query) ? query.get('aliases', true) : undefined
      connections.push({ source: literal !== undefined ? String(literal) : selected, target: destination,
        kind: literal !== undefined ? 'Fixed search text' : isMap(aliases) ? 'Search with aliases' : 'Terminology search',
        detail: from && from !== 'value' ? `Query from ${String(from)}` : undefined })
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
  walk(node, target, undefined, true)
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
        return {
          path: isSeq(list) ? `${path}.rules.${index + 1}` : path,
          sources: [...sources], summary,
          connections: connectionsFor(node, target),
          condition: isMap(node) && node.has('when') ? String(node.get('when', true)) : '',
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

export default function MappingDiagram({ value, disabled, onChange, onYaml }: {
  value: string; disabled: boolean; onChange: (text: string) => void; onYaml: () => void
}) {
  const [sectionPath, setSectionPath] = useState('')
  const [browse, setBrowse] = useState<'source' | 'destination' | 'all'>('all')
  const [sourceField, setSourceField] = useState('')
  const [rulePath, setRulePath] = useState('')
  const [filter, setFilter] = useState('')
  const [searchOpen, setSearchOpen] = useState(false)
  const [selectedOnly, setSelectedOnly] = useState(false)
  const [overview, setOverview] = useState<'table' | 'diagram'>('table')
  const sections = mappingDiagram(value)
  const section = sections.find(item => item.path === sectionPath) || sections[0]
  const sourceFields = [...new Set(sections.flatMap(section => section.rules.flatMap(rule => rule.sources)))].sort((a, b) => a.localeCompare(b))
  const source = sourceFields.includes(sourceField) ? sourceField : sourceFields[0]
  const entries = sections.flatMap(owner => owner.rules.map(item => ({ owner, item })))
  const matchingEntries = entries.filter(({owner, item}) =>
    (browse === 'all' || (browse === 'source' ? item.sources.includes(source) : owner === section)) &&
    `${item.sources.join(' ')} ${item.connections.map(connection => `${connection.source} ${connection.target} ${connection.kind}`).join(' ')}`.toLowerCase().includes(filter.toLowerCase()))
  const matching = matchingEntries.map(entry => entry.item)
  const rule = matching.find(item => item.path === rulePath) || matching[0]
  const ruleSection = matchingEntries.find(entry => entry.item === rule)?.owner
  const { fields, problem } = mappingFields(value)
  const editable = rule ? fields.filter(field => field.path.startsWith(`${rule.path}.`)) : []
  const overviewGroups = new Map<string, typeof entries>()
  for (const entry of matchingEntries.filter(({item}) => !selectedOnly || item === rule)) {
    const key = entry.item.sources[0] || 'No explicit source field'
    overviewGroups.set(key, [...(overviewGroups.get(key) || []), entry])
  }
  return <div className="mapping-visual">
    <p className="mapping-intro">Choose a source field. Follow its connections. Edit the selected rule on the right.</p>
    {!section ? <p role="status">{problem || 'This view currently supports Beacon mappings. Use YAML for other mappings.'}</p> : <>
      <div className="mapping-browse-modes" role="group" aria-label="Browse mappings">
        {([{id: 'all', label: 'All mappings'}, {id: 'source', label: 'By source field'}, {id: 'destination', label: 'By Beacon destination'}] as const).map(mode => <button key={mode.id} aria-pressed={browse === mode.id} onClick={() => { setBrowse(mode.id); setRulePath(''); setFilter(''); setSelectedOnly(false) }}>{mode.label}</button>)}
      </div>
      <div className="mapping-browser-bar">
      {browse === 'source' ? <label className="mapping-section-picker">Source field<select value={source || ''} onChange={event => { setSourceField(event.target.value); setRulePath(''); setFilter('') }}>
        {sourceFields.map(field => <option key={field} value={field}>{field} ({entries.filter(entry => entry.item.sources.includes(field)).length} rules)</option>)}
      </select></label> : browse === 'destination' ? <label className="mapping-section-picker">Mapping section<select value={section.path} onChange={event => { setSectionPath(event.target.value); setRulePath(''); setFilter('') }}>
        {sections.map(item => <option key={item.path} value={item.path}>{item.target} ({item.rules.length} {item.rules.length === 1 ? 'rule' : 'rules'})</option>)}
      </select></label> : <p className="muted">All rules, grouped by their first source field. Select a connection to edit its rule.</p>}</div>
      <details className="mapping-guide"><summary>How to read this mapping</summary>
        <p>Arrows describe the mapping, not converted records. Source browsing lists fields referenced in the mapping, not every input column. Each matching rule is shown in full. Use destination browsing for rules without source fields.</p>
        <div className="mapping-action-legend" aria-label="Mapping action colors">{(['read', 'search', 'query', 'fixed'] as const).map(action => <ActionLabel key={action} action={action} />)}</div>
      </details>
      <div className="mapping-visual-tools"><button aria-label={searchOpen ? 'Close mapping search' : 'Search mappings'} aria-expanded={searchOpen} onClick={() => { setSearchOpen(!searchOpen); setFilter('') }}><Search aria-hidden="true" /></button>
        {searchOpen && <label>Find source or destination<input autoFocus type="search" value={filter} onChange={event => setFilter(event.target.value)} /></label>}
        <label><input type="checkbox" checked={selectedOnly} onChange={event => setSelectedOnly(event.target.checked)} />Show only this rule</label></div>
      {browse === 'all' && <div className="mapping-actions" aria-label="Overview display"><button aria-pressed={overview === 'table'} onClick={() => setOverview('table')}>Table</button><button aria-pressed={overview === 'diagram'} onClick={() => setOverview('diagram')}>Diagram</button></div>}
      {ruleSection?.defaults && <p className="muted">The selected rule also uses shared defaults. Inspect them in Rule details; they are not expanded into these arrows.</p>}
      <div className="mapping-visual-layout">
        <div className="mapping-canvas" aria-label="Mapping connections">
          <header className="mapping-canvas-title"><div><small>{browse === 'all' ? 'OVERVIEW' : browse === 'source' ? 'SOURCE FIELD' : 'DESTINATION'}</small><h2>{browse === 'all' ? 'All mappings' : browse === 'source' ? source || 'No source fields' : section.target}</h2></div><span>{matching.length} {matching.length === 1 ? 'rule' : 'rules'}</span></header>
          {browse !== 'all' && <div className="mapping-flow-heading"><span>Read from</span><span>Action</span><span>Write to Beacon</span></div>}
          {!matching.length && <p>No connections match this selection.</p>}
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
            <span className={`mapping-node mapping-transform mapping-action-${actionFor(connection.kind)}`}><span><ActionLabel action={actionFor(connection.kind)} />{connection.kind === 'Search with aliases' && <small>Uses reviewed aliases</small>}{connection.kind === 'Multiple source fields' && <small>Uses several fields</small>}{connection.detail && <small>{connection.detail}</small>}</span></span>
            <Arrow />
            <span className="mapping-node mapping-target"><Database aria-hidden="true" /><span><small>{connection.target.split('.')[0]}</small>{connection.target.split('.').slice(1).join('.')}</span></span>
          </button>)}</div>)}
        </div>
        {rule && <aside className="mapping-rule-panel" aria-label="Selected mapping rule">
          <header className="mapping-details-title"><h2>Edit rule</h2><span>Changes update YAML</span></header><code>{rule.path}</code>
          <div className="mapping-action-legend">{[...new Set(rule.connections.map(connection => actionFor(connection.kind)))].map(action => <ActionLabel key={action} action={action} />)}</div>
          {rule.condition && <div className="mapping-rule-yaml"><strong>Condition</strong><pre>{rule.condition}</pre></div>}
          {ruleSection?.defaultsYaml && <details className="mapping-rule-yaml"><summary>Shared defaults (rule values take precedence)</summary><pre>{ruleSection.defaultsYaml}</pre></details>}
          {editable.map(field => <label className="mapping-field" key={field.path}><span>{field.label}</span><code>{field.path.slice(rule.path.length + 1)}</code>
            <input aria-label={field.path} disabled={disabled} value={field.value} onChange={event => {
              if (browse === 'source' && field.path.endsWith('.sourceField') && field.value === source) setSourceField(event.target.value)
              onChange(replaceMappingField(value, field, event.target.value))
            }} />
          </label>)}
          {!editable.length && <p>This rule has no form-editable values.</p>}
          <details className="mapping-rule-yaml"><summary>Full rule YAML</summary><pre>{rule.yaml}</pre></details>
          <button onClick={onYaml}><Braces aria-hidden="true" />Edit in YAML</button>
          <p className="muted">Validate edits before running. To add connections or change complex rules, use YAML.</p>
        </aside>}
      </div>
    </>}
  </div>
}
