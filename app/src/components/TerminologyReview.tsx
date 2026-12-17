import { Fragment, useDeferredValue, useState } from 'react'
import { BookOpen, Save, Search } from 'lucide-react'
import DataTable from './DataTable'
import DatabasePicker from './DatabasePicker'
import type {TermSearchRequest} from './TermSearch'
import { auditLookup } from '../termLookup'
import { ACTIONS, ACTIONABLE, actionMetadata, decisionSource } from '../terminology'
import type { Artifact, ReviewAction, TerminologyAudit, TerminologyAuditRow } from '../types'

type ReviewFilter = 'actionable' | 'all' | ReviewAction

function text(value: string | number | null | undefined) {
  return value === null || value === undefined || value === '' ? '—' : String(value)
}

function score(value: string | number | null | undefined) {
  if (value === null || value === undefined || value === '') return '—'
  const numeric = Number(value)
  return Number.isFinite(numeric) ? numeric.toFixed(4) : String(value)
}

function fieldLabel(field: string) {
  return field.replaceAll('_', ' ').replace(/^./, (character) => character.toUpperCase())
}

function decisionReason(row: TerminologyAuditRow) {
  switch (row.decision_reason?.replace(/^mapped_/, '')) {
    case 'direct_mapping': return 'Assigned without a lookup'
    case 'source_value_preserved': return 'Source value kept'
    case 'not_searched': return 'No lookup performed'
    case 'no_candidate': return 'No matching term'
    case 'no_standard_concept': return 'No eligible standard concept'
    case 'identifier_standard': return 'Exact standard concept'
    case 'identifier_maps_to_standard': return 'Mapped to a standard concept'
    case 'domain_label_exact': return 'Exact label match'
    case 'identifier_ambiguous': return 'Multiple concepts share this code'
    case 'label_ambiguous': return 'Multiple concepts share this label'
    case 'mapping_ambiguous': return 'Multiple standard concepts'
    case 'similarity_ambiguous': return 'Tied similarity scores'
    case 'domain_label_similarity':
    case 'similarity_accepted': return 'Similarity match'
    case 'score_below_threshold': return 'Below the minimum score'
    case 'inactive_exact_label': return 'Exact label: inactive'
    case 'non_standard_exact_label': return 'Exact label: non-standard'
    case 'inactive_and_non_standard_labels': return 'Exact label: inactive and non-standard'
    default: return fieldLabel(row.decision_reason || 'not recorded')
  }
}

const runSettings = new Set([
  'configured_search_mode', 'text_similarity_method', 'min_text_similarity_score', 'levenshtein_weight',
])
const occurrenceFields = new Set(['row', 'source_record', 'source_value', 'source_label', 'match_source'])

function hasValue(value: unknown) {
  return value !== null && value !== undefined && value !== ''
}

function Evidence({members, onSearch}: {
  members: TerminologyAuditRow[]
  onSearch?: (request: TermSearchRequest) => void
}) {
  const row = members[0]
  const repeated = members.length > 1
  const sources = members.map(decisionSource)
  const origin = repeated ? [...new Set(sources)].map(source =>
    source+' × '+sources.filter(value => value === source).length).join(' · ') : sources[0]
  const searched = row.effective_search_mode !== 'not_used' && !!(row.lookup_column || row.lookup_query)
  const column = row.lookup_column === 'id' ? 'Code' : row.lookup_column === 'concept_id' ? 'OMOP concept ID' : 'Label'

  // An exact hit also gets a score of 1, even in a mixed or fuzzy run.
  const scored = hasValue(row.best_candidate_score) && (
    row.retrieval_path === 'all_tokens' || row.retrieval_path === 'one_token_relaxed' ||
    row.lookup_resolution === 'similarity' || row.lookup_resolution === 'domain_label_similarity'
  )
  const candidate = [row.best_candidate_label, row.best_candidate_id].filter(Boolean).join(' · ')
  const fields = Object.entries(row).filter(([field, value]) =>
    hasValue(value) && !(repeated && occurrenceFields.has(field)))
  const settings = fields.filter(([field]) => runSettings.has(field))

  return <>
    <div className="evidence-heading">
      <h4>Match details</h4>
      {onSearch && row.ontology && <button className="text-button" onClick={()=>onSearch(auditLookup(row))}>
        <Search aria-hidden="true"/>Search {row.ontology}.db
      </button>}
    </div>
    <dl aria-label="Match details">
      {searched && row.ontology && <div><dt>Database</dt><dd>{row.ontology.toUpperCase()}</dd></div>}
      {searched && row.lookup_column && <div><dt>Search by</dt><dd>{column}</dd></div>}
      <div><dt>Source</dt><dd>{origin}</dd></div>
      <div><dt>Result</dt><dd>{decisionReason(row)}</dd></div>
    </dl>
    {row.review_action === 'review_mapping' && <MappingEvidence row={row} onSearch={onSearch}/>}
    {scored && <>
      <h4>Similarity scoring</h4>
      <dl aria-label="Similarity scoring">
        {candidate && row.review_action === 'resolve_or_accept_fallback' &&
          <div className="evidence-candidate"><dt>Best candidate (not assigned)</dt><dd>{candidate}</dd></div>}
        {row.text_similarity_method && <div><dt>Method</dt><dd>{fieldLabel(String(row.text_similarity_method))}</dd></div>}
        <div><dt>Score</dt><dd>{score(row.best_candidate_score)}</dd></div>
        {hasValue(row.min_text_similarity_score) && <div><dt>Minimum score</dt><dd>{row.min_text_similarity_score}</dd></div>}
        {hasValue(row.score_margin) && <div><dt>Score gap</dt><dd>{score(row.score_margin)}</dd></div>}
        {row.effective_search_mode === 'fuzzy' && hasValue(row.levenshtein_weight) &&
          <div><dt>Levenshtein weight</dt><dd>{row.levenshtein_weight}</dd></div>}
      </dl>
    </>}
    {repeated && <details>
      <summary>Occurrences in preview ({members.length})</summary>
      <ul>{members.map((member, index) => <li key={index}>
        Row {text(member.row)} · value {text(member.source_value)} · label {text(member.source_label)}
        {member.source_record ? ` · record ${member.source_record}` : ''}{member.match_source ? ` · ${member.match_source}` : ''}
      </li>)}</ul>
    </details>}
    <details>
      <summary>Technical details</summary>
      <dl>{fields.filter(([field]) => !runSettings.has(field)).map(([field, value]) =>
        <div key={field}><dt>{fieldLabel(field)}</dt><dd>{value}</dd></div>)}</dl>
      {settings.length > 0 && <>
        <h4>Run settings</h4>
        <dl>{settings.map(([field, value]) =>
          <div key={field}><dt>{fieldLabel(field)}</dt><dd>{value}</dd></div>)}</dl>
      </>}
    </details>
  </>
}

function MappingEvidence({row, onSearch}: {
  row: TerminologyAuditRow
  onSearch?: (request: TermSearchRequest) => void
}) {
  const conceptId = row.best_candidate_id?.match(/^OHDSI:(\d+)$/)?.[1]
  return <div className="audit-mapping">
    <strong>{row.best_candidate_label
      ? 'Suggested only: '+row.best_candidate_label+' ('+row.best_candidate_id+')'
      : 'No single standard replacement found.'}</strong>
    {onSearch && conceptId && <button type="button" className="text-button"
      onClick={()=>onSearch({database:'ohdsi',column:'concept_id',query:conceptId})}>
      <Search/>Inspect suggestion
    </button>}
    <div>Mapping path: {row.mapping_path}</div>
  </div>
}

function groupDecisions(rows: TerminologyAuditRow[]) {
  const groups = new Map<string, { row: TerminologyAuditRow; index: number; members: TerminologyAuditRow[] }>()
  rows.forEach((row, index) => {
    // Failed lookups are work items, even when participants have different raw values.
    const ignored = ['row', 'source_record', 'match_source']
    if (row.review_action === 'resolve_or_accept_fallback' || row.review_action === 'review_mapping') ignored.push('source_value', 'source_label')
    const key = JSON.stringify(Object.entries(row)
      .filter(([field]) => !ignored.includes(field))
      .sort(([a], [b]) => a.localeCompare(b)))
    const existing = groups.get(key)
    if (existing) existing.members.push(row)
    else groups.set(key, { row, index, members: [row] })
  })
  return [...groups.values()]
}

export default function TerminologyReview({
  audit,
  report,
  onDownload,
  onHelp,
  onSearch,
}: {
  audit: TerminologyAudit
  report: Artifact
  onDownload: (artifact: Artifact) => void
  onHelp: () => void
  onSearch?: (request: TermSearchRequest) => void
}) {
  const actionableCount = Array.from(ACTIONABLE)
    .reduce((total, action) => total + (audit.counts[action] || 0), 0)
  const defaultFilter: ReviewFilter = actionableCount > 0 ? 'actionable' : 'all'
  const [filter, setFilter] = useState<ReviewFilter>(defaultFilter)
  const [query, setQuery] = useState('')
  const [databases, setDatabases] = useState<string[]>()
  const [expanded, setExpanded] = useState<number>()
  const [unique, setUnique] = useState(true)
  const deferredQuery = useDeferredValue(query.trim().toLocaleLowerCase())

  const ontologies = Array.from(new Set(audit.rows.flatMap(row=>row.ontology ? [row.ontology] : []))).sort()
  // Completed run results are immutable, but polling creates fresh objects.
  // Keep review controls stable; the parent keys this component by run ID.
  const groups = groupDecisions(audit.rows)
  const entries = unique ? groups : audit.rows.map((row, index) => ({row, index, members: [row]}))
  const needsReview = entries.filter(entry=>ACTIONABLE.has(entry.row.review_action)).length
  const rows = entries.filter(({row, members}) => {
    if (filter === 'actionable' && !ACTIONABLE.has(row.review_action)) return false
    if (filter !== 'actionable' && filter !== 'all' && row.review_action !== filter) return false
    if (databases && (!row.ontology || !databases.includes(row.ontology))) return false
    if (!deferredQuery) return true
    return members.some((row) => [
      row.source_field,
      row.source_value,
      row.source_label,
      row.lookup_query,
      row.converted_term_label,
      row.converted_term_id,
      row.best_candidate_label,
      row.best_candidate_id,
      row.mapping_path,
    ].some((value) => String(value ?? '').toLocaleLowerCase().includes(deferredQuery)))
  })

  return (
    <section className="terminology-review" aria-labelledby="terminology-review-title">
      <header className="terminology-review-heading">
        <div>
          <h3 id="terminology-review-title">Terminology review</h3>
          <p className={audit.truncated ? 'audit-partial' : ''}>
            {audit.truncated ? 'Preview: '+audit.previewRows.toLocaleString()+' of '+audit.totalDecisions.toLocaleString()+' decisions. Excel includes all decisions.'
              : audit.totalDecisions.toLocaleString()+' decisions'}
          </p>
        </div>
        <div className="audit-actions">
          <button type="button" className="text-button" onClick={onHelp} title="How to review terms. Actions are not clinical confidence scores."><BookOpen aria-hidden="true" />How to review</button>
          <button className="secondary" type="button" onClick={() => onDownload(report)}><Save aria-hidden="true" />Save Excel report...</button>
        </div>
      </header>

      <div className="audit-summary" aria-label="Terminology decision summary">
        {ACTIONS.filter(item=>item.action !== 'review_mapping' || audit.counts.review_mapping).map((item) => (
          <button
            type="button"
            className={`audit-summary-card audit-${item.action}`}
            title={item.description}
            aria-description={item.description}
            aria-pressed={filter === item.action}
            onClick={() => setFilter(item.action)}
            key={item.action}
          >
            <span>{item.label}</span>
            <strong>{entries.filter(({row})=>row.review_action===item.action).length.toLocaleString()}</strong>
            {(unique || audit.truncated) && <small>{(audit.counts[item.action] || 0).toLocaleString()} total</small>}
          </button>
        ))}
      </div>

      <div className="audit-toolbar">
        <label><select aria-label="Display" title="Unique terms group repeated decisions for the same field and lookup." value={unique ? 'unique' : 'all'} onChange={(event) => { setUnique(event.target.value === 'unique'); setExpanded(undefined) }}><option value="unique">Unique terms</option><option value="all">All occurrences</option></select></label>
        <div className="audit-view-switch" role="group" aria-label="Terminology review scope">
          <button type="button" aria-pressed={filter === 'actionable'} onClick={() => setFilter('actionable')}>Needs review <span>{needsReview.toLocaleString()}</span></button>
          <button type="button" aria-pressed={filter === 'all'} onClick={() => setFilter('all')}>All <span>{entries.length.toLocaleString()}</span></button>
        </div>
        <label><input aria-label="Search decisions" type="search" value={query} onChange={(event) => setQuery(event.target.value)} placeholder="Filter decisions" /></label>
        {!!ontologies.length && <DatabasePicker label="Filter decisions by database" allLabel="All databases in preview"
          available={ontologies} selection={databases} onChange={setDatabases}/>}
      </div>

      <DataTable className="audit-table" scrollClass="audit-table-scroll" label="Terminology review decisions"
        rows={rows} filter={JSON.stringify([deferredQuery,filter,databases,unique])} empty="No decisions match the current review filters."
        columns={[
          {label:'Source', value:entry=>entry.row.source_value},
          {label:'Lookup', value:entry=>entry.row.lookup_query},
          {label:'Output', value:entry=>entry.row.converted_term_label},
          {label:'Score', value:entry=>entry.row.best_candidate_score},
          {label:'Action', value:entry=>actionMetadata(entry.row.review_action).shortLabel},
          ...(unique ? [{label:audit.truncated?'Occurrences in preview':'Occurrences',value:(entry: typeof rows[number])=>entry.members.length}] : []),
          {label:''},
        ]}
        renderRow={({row, index, members}) => {
              const metadata = actionMetadata(row.review_action)
              const isExpanded = expanded === index
              const isMapping = row.review_action === 'review_mapping'
              return (
                <Fragment key={`${row.row ?? 'row'}-${row.source_field ?? 'field'}-${index}`}>
                  <tr className={`audit-row audit-row-${row.review_action}`}>
                    <td><strong>{unique ? [...new Set(members.map((member) => text(member.source_value)))].join(', ') : text(row.source_value)}</strong><small>{text(row.source_field)}{!unique && row.row ? ` · row ${row.row}` : ''}</small></td>
                    <td><strong>{text(row.lookup_query)}</strong><small>{text(row.ontology)}</small></td>
                    <td><strong>{text(row.converted_term_label)}</strong><small>{text(row.converted_term_id)}{isMapping && ' (OMOP concept ID 0)'}</small></td>
                    <td title={isMapping ? undefined : 'Best candidate: '+text(row.best_candidate_label)+' · Gap: '+score(row.score_margin)}>{score(row.best_candidate_score)}</td>
                    <td><span title={metadata.description} className={`audit-action audit-action-${row.review_action}`}>{metadata.shortLabel}</span>{ACTIONABLE.has(row.review_action) && <small>{decisionReason(row)}</small>}</td>
                    {unique && <td>{members.length.toLocaleString()}</td>}
                    <td><button type="button" className="text-button" aria-expanded={isExpanded} onClick={() => setExpanded(isExpanded ? undefined : index)}>{isExpanded ? 'Close' : 'Evidence'}</button></td>
                  </tr>
                  {isExpanded && <tr className="audit-evidence-row"><td colSpan={unique ? 7 : 6}>
                    <Evidence members={members} onSearch={onSearch}/>
                  </td></tr>}
                </Fragment>
              )
        }}/>
    </section>
  )
}
