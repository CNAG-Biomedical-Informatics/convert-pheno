import { Fragment, useDeferredValue, useMemo, useState } from 'react'
import { ArrowLeft, ArrowRight, BookOpen, GitBranch, Play, Save, Search, Undo2 } from 'lucide-react'
import DataTable from './DataTable'
import DatabasePicker from './DatabasePicker'
import type {TermSearchRequest} from './TermSearch'
import { auditLookup } from '../termLookup'
import { reviewColumn, reviewRule, reviewSearch } from '../reviewEdits'
import type { RunReview } from '../useRunReview'
import { ACTIONS, ACTIONABLE, actionMetadata, decisionSource, decisionReason, fieldLabel } from '../terminology'
import type { Artifact, ReviewAction, ReviewScope, TerminologyAudit, TerminologyAuditRow } from '../types'

type ReviewFilter = 'actionable' | 'all' | ReviewAction

function text(value: string | number | null | undefined) {
  return value === null || value === undefined || value === '' ? '—' : String(value)
}

function score(value: string | number | null | undefined) {
  if (value === null || value === undefined || value === '') return '—'
  const numeric = Number(value)
  return Number.isFinite(numeric) ? numeric.toFixed(4) : String(value)
}


const runSettings = new Set([
  'configured_search_mode', 'text_similarity_method', 'min_text_similarity_score', 'levenshtein_weight',
])
const occurrenceFields = new Set(['row', 'source_record', 'source_value', 'source_label', 'match_source'])

function hasValue(value: unknown) {
  return value !== null && value !== undefined && value !== ''
}

function DraftChanges({review}: {review:RunReview}) {
  const {changes,busy} = review
  if (!changes.length) return <p className="review-tip">Open <strong>Evidence</strong> to review a match or edit a value lookup.</p>
  return <section className="review-draft" aria-label="Mapping changes">
    <header>
      <strong>{changes.length} draft {changes.length===1 ? 'change' : 'changes'}</strong>
      <span>The results below are from the original run.</span>
      <button className="primary" disabled={busy} onClick={review.rerun}>
        <Play aria-hidden="true"/>{busy ? 'Checking...' : 'Check & rerun'}
      </button>
    </header>
    <ul>{changes.map(({field,key,value,query},index)=>
      <li key={JSON.stringify([field,key,query.path])}>
        <button className="text-button" title="Open in Mapping" onClick={()=>review.openMapping(field)}>
          <GitBranch aria-hidden="true"/>{field}
        </button>
        <strong>{key}</strong><ArrowRight aria-label="maps to"/>
        <span>{typeof value==='string' ? 'Look up '+value : value.id+' · '+value.label}</span>
        <button disabled={busy} title="Undo this change" aria-label={'Undo '+field+' = '+key} onClick={()=>review.remove(index)}>
          <Undo2 aria-hidden="true"/>
        </button>
      </li>)}
    </ul>
  </section>
}

function Evidence({members, onSearch, review, target}: {
  members: TerminologyAuditRow[]
  onSearch?: (request: TermSearchRequest) => void
  review?: RunReview
  target?: string
}) {
  const row = members[0]
  // Job polling replaces audit objects; do not reparse the YAML on each poll.
  const links = useMemo(()=>reviewColumn(review?.original,row.source_field),[review?.original,row.source_field])
  const rule = review && reviewRule(links,members,target)
  const pending = rule && review.changes.some(change=>change.field===rule.field && change.key===rule.key &&
    change.query.target===rule.query.target)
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
      {pending ? <span className="review-pending">Edited in draft</span>
        : review && !rule && row.source_field && row.ontology!=='ohdsi' &&
          <button className="text-button" onClick={()=>review.openMapping(row.source_field!)}>
            <GitBranch aria-hidden="true"/>View rule
          </button>}
      {onSearch && row.ontology && <button disabled={review?.busy} className={rule && !pending ? 'primary' : 'text-button'}
        onClick={()=>onSearch(rule && !pending ? reviewSearch(row,rule,review.apply) : auditLookup(row))}>
        <Search aria-hidden="true"/>{rule && !pending ? 'Search & edit mapping' : 'Search '+row.ontology+'.db'}
      </button>}
    </div>
    {review && !rule && new Set(members.map(item=>item.source_label)).size>1 &&
      <p className="review-tip">Several labels share this lookup. Choose <strong>All occurrences</strong> to review them separately.</p>}
    <dl aria-label="Match details">
      {target && <div><dt>Destination</dt><dd>{target}</dd></div>}
      {searched && row.ontology && <div><dt>Database</dt><dd>{row.ontology.toUpperCase()}</dd></div>}
      {searched && row.lookup_column && <div><dt>Search by</dt><dd>{column}</dd></div>}
      <div><dt>Source</dt><dd>{origin}</dd></div>
      {row.source_value_note && row.source_label && members.every(item => item.source_label === row.source_label) &&
        <div><dt>Original label</dt><dd>{row.source_label}</dd></div>}
      <div><dt>Result</dt><dd>{decisionReason(row.decision_reason)}</dd></div>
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

function groupDecisions(rows: TerminologyAuditRow[], destinations?: ReadonlyMap<TerminologyAuditRow,string>) {
  const groups = new Map<string, { row: TerminologyAuditRow; index: number; members: TerminologyAuditRow[] }>()
  rows.forEach((row, index) => {
    // Failed lookups are work items, even when participants have different raw values.
    const ignored = ['row', 'source_record', 'match_source']
    if (row.review_action === 'resolve_or_accept_fallback' || row.review_action === 'review_mapping') ignored.push('source_value', 'source_label')
    const key = JSON.stringify([destinations?.get(row),Object.entries(row)
      .filter(([field]) => !ignored.includes(field))
      .sort(([a], [b]) => a.localeCompare(b))])
    const existing = groups.get(key)
    if (existing) existing.members.push(row)
    else groups.set(key, { row, index, members: [row] })
  })
  return [...groups.values()]
}

function selectedDecisions(audit: TerminologyAudit, scope: ReviewScope) {
  const rows = scope.decisions.map(i => audit.rows[i]).filter(Boolean)
  const counts: TerminologyAudit['counts'] = {}
  for (const {review_action} of rows) counts[review_action] = (counts[review_action] || 0) + 1
  return {...audit, rows, counts, totalDecisions:scope.check.count, previewRows:rows.length,
    truncated:scope.check.count > rows.length}
}

export default function TerminologyReview({
  audit: fullAudit,
  review,
  destinations,
  report,
  onDownload,
  onHelp,
  onSearch,
  scope:selection,
  onClearScope,
  onBack,
}: {
  audit: TerminologyAudit
  review?: RunReview
  destinations?: ReadonlyMap<TerminologyAuditRow,string>
  report: Artifact
  onDownload: (artifact: Artifact) => void
  onHelp: () => void
  onSearch?: (request: TermSearchRequest) => void
  scope?: ReviewScope | 'all'
  onClearScope?: () => void
  onBack?: () => void
}) {
  const scope = selection === 'all' ? undefined : selection
  const audit = scope ? selectedDecisions(fullAudit, scope) : fullAudit
  const actionableCount = Array.from(ACTIONABLE)
    .reduce((total, action) => total + (audit.counts[action] || 0), 0)
  const defaultFilter: ReviewFilter = !selection && actionableCount > 0 ? 'actionable' : 'all'
  const [filter, setFilter] = useState<ReviewFilter>(defaultFilter)
  const [query, setQuery] = useState('')
  const [databases, setDatabases] = useState<string[]>()
  const [expanded, setExpanded] = useState<number>()
  const [unique, setUnique] = useState(true)
  const deferredQuery = useDeferredValue(query.trim().toLocaleLowerCase())

  const ontologies = Array.from(new Set(audit.rows.flatMap(row=>row.ontology ? [row.ontology] : []))).sort()
  const omopOnly = fullAudit.rows.length > 0 && fullAudit.rows.every(row=>row.ontology==='ohdsi')
  // Completed run results are immutable, but polling creates fresh objects.
  // Keep review controls stable; the parent keys this component by run ID.
  const groups = groupDecisions(audit.rows,destinations)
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
      row.source_value_note,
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
              : audit.totalDecisions.toLocaleString()+(audit.totalDecisions === 1 ? ' decision' : ' decisions')}
          </p>
        </div>
        <div className="audit-actions">
          <button type="button" className="text-button" onClick={onHelp} title="How to review terms. Actions are not clinical confidence scores."><BookOpen aria-hidden="true" />How to review</button>
          <button className="secondary" type="button" onClick={() => onDownload(report)}><Save aria-hidden="true" />{scope ? 'Save full Excel report...' : 'Save Excel report...'}</button>
        </div>
      </header>
      {review && (omopOnly
        ? <p className="review-tip">This audit shows the OHDSI lookup. To review source values, run the same mapping to <strong>Beacon v2</strong>.</p>
        : <DraftChanges review={review}/>)}

      {selection && <div className="audit-scope">
        <button onClick={onBack}><ArrowLeft aria-hidden="true"/>Back to report</button>
        {scope && <>
          <span><strong>{scope.check.source}</strong> <ArrowRight aria-label="to"/> <strong>{scope.check.target}</strong>
            <small>{decisionReason(scope.check.reason)}</small></span>
          <button onClick={onClearScope}>Show all terms</button>
        </>}
      </div>}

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
                    <td><strong>{unique ? [...new Set(members.map((member) => text(member.source_value)))].join(', ') : text(row.source_value)}</strong>
                      <small>{text(row.source_field)}{!unique && row.row ? ` · row ${row.row}` : ''}</small>
                      {row.source_value_note && <small>{row.source_value_note}</small>}
                    </td>
                    <td><strong>{text(row.lookup_query)}</strong><small>{text(row.ontology)}</small></td>
                    <td><strong>{text(row.converted_term_label)}</strong><small>{text(row.converted_term_id)}{isMapping && ' (OMOP concept ID 0)'}</small></td>
                    <td title={isMapping ? undefined : 'Best candidate: '+text(row.best_candidate_label)+' · Gap: '+score(row.score_margin)}>{score(row.best_candidate_score)}</td>
                    <td><span title={metadata.description} className={`audit-action audit-action-${row.review_action}`}>{metadata.shortLabel}</span>{ACTIONABLE.has(row.review_action) && <small>{decisionReason(row.decision_reason)}</small>}</td>
                    {unique && <td>{members.length.toLocaleString()}</td>}
                    <td><button type="button" className="text-button" aria-expanded={isExpanded} onClick={() => setExpanded(isExpanded ? undefined : index)}>{isExpanded ? 'Close' : 'Evidence'}</button></td>
                  </tr>
                  {isExpanded && <tr className="audit-evidence-row"><td colSpan={unique ? 7 : 6}>
                    <Evidence members={members} onSearch={onSearch} review={omopOnly ? undefined : review} target={destinations?.get(row)}/>
                  </td></tr>}
                </Fragment>
              )
        }}/>
    </section>
  )
}
