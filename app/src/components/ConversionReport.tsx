import { useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import { ArrowRight, BookOpen, ChevronDown, Columns3, Database, FileJson, Files, Info, ListChecks, Network, Rows3, Save, Table2, TriangleAlert } from 'lucide-react'
import type { BeaconInput, Conversion, ConversionReport as Report, MappingCheck, RecordCount, ReportDetail, ReportDetails, ReportExample, ReportExamples, ReportStage, ReviewScope, TerminologyAuditRow } from '../types'
import { getReportExamples } from '../api'
import { decisionReason, fieldLabel } from '../terminology'
import DataTable from './DataTable'

export function BeaconInputVersion({input}: {input: BeaconInput}) {
  const source = input.inputVersionSource
  const version = 'inputVersion' in input ? input.inputVersion : 'v2'
  const reason = source === 'mixed' ? 'mixed layouts'
    : source === 'undetermined' ? 'version unspecified'
    : source === 'selected' ? 'user-specified'
    : source === 'metadata' ? 'declared in metadata'
    : 'inferred from ' + source
  return <span>Input: Beacon {version} ({reason})</span>
}

type Props = {
  report: Report
  routes?: ReadonlyMap<string, Conversion>
  onSave?: () => void
  onReview?: (scope?: ReviewScope) => void
  details?: ReportDetails
  decisions?: TerminologyAuditRow[]
  examplesFor?: string
}

type StageProps = {
  stage: ReportStage
  details?: Record<number, ReportDetail>
  examples?: Record<number, ReportExample>
  decisions?: TerminologyAuditRow[]
  onReview?: Props['onReview']
  canAudit?: boolean
}

const sections = {
  records: {label:'Records', icon:Rows3},
  field: {label:'Fields', icon:Columns3},
  terminology: {label:'Terminology', icon:BookOpen},
  relationship: {label:'People and visits', icon:Network},
} as const
type Section = keyof typeof sections
const format = new Intl.NumberFormat()
const percent = new Intl.NumberFormat(undefined, {style:'percent',maximumFractionDigits:1})
const outcome = (key: string) => key === 'derived_id' ? 'Local ID'
  : key === 'source_id_used' ? 'Used source ID' : fieldLabel(key)

function count(n: number, singular: string, plural = singular + 's') {
  return format.format(n) + ' ' + (n === 1 ? singular : plural)
}

function Format({model, records}: {model: Conversion['target']; records?: string}) {
  const Icon = model.kind === 'tables' ? Database : model.kind === 'csv' ? Table2 : model.kind === 'json' ? FileJson : Files
  return <span className="report-format">
    <span className={'report-format-icon format-' + model.id}><Icon aria-hidden="true"/></span>
    <span>{model.label}{records && <small>{records}</small>}</span>
  </span>
}

// Show the main record flow, never a sum of people and their nested events.
function RecordFlow({rows, route, name}: {rows: RecordCount[]; route?: Conversion; name: string}) {
  const people = rows.filter(row => ['individuals', 'PERSON', 'Phenopackets'].includes(row.target))
  const [main, other] = people.length ? people : rows.filter(row => row.target === 'biosamples')
  const unit = (key: string, n: number) => {
    switch (key) {
      case 'COMPOSITION': return count(n, 'composition')
      case 'Source rows': return count(n, 'source row')
      case 'ODM subjects':
      case 'ODM study events': return count(n, 'ODM study event')
      case 'Person fragments': return count(n, 'person fragment')
      case 'individuals': return count(n, 'individual')
      case 'Clinical patients': return count(n, 'patient row')
      case 'Patient': return count(n, 'Patient resource')
      case 'Specimen': return count(n, 'Specimen resource')
      case 'Clinical samples': return count(n, 'sample row')
      case 'Phenopacket biosamples': return count(n, 'Phenopacket biosample')
      case 'biosamples': return count(n, 'biosample')
      case 'DM':
      case 'PATIENT_DIMENSION':
      case 'DEMOGRAPHIC': return count(n, key + ' row')
      case 'PERSON': return count(n, 'PERSON row')
      case 'Phenopackets': return count(n, 'Phenopacket')
      default: return format.format(n) + ' ' + key
    }
  }
  const source = main && !other ? unit(main.source, main.input) : undefined
  const target = main && !other ? unit(main.target, main.written) : undefined
  if (!route) return <h2>{name}{source && <small>{source} <ArrowRight aria-label="to"/> {target}</small>}</h2>
  return <h2 className="report-flow">
    <Format model={route.source} records={source}/>
    <span className="report-connector"><ArrowRight aria-label="to"/></span>
    <Format model={route.target} records={target}/>
  </h2>
}

const recordHelp = {
  skipped: 'Convert-Pheno could not write the entry. Check for a missing value, ID or mapping.',
  excluded: 'A rule left the entry out on purpose. For example, a mapping may include only positive findings.',
}

function RecordTable({rows}: {rows: RecordCount[]}) {
  const id = useId()
  const skipped = rows.some(row => row.skipped > 0)
  const excluded = rows.some(row => row.excluded > 0)
  const [filter, setFilter] = useState<'skipped' | 'excluded' | 'all'>(skipped ? 'skipped' : excluded ? 'excluded' : 'all')
  const notes = rows.some(row => row.note)
  function filterButton(key: keyof typeof recordHelp, label: string) {
    return <span className="record-filter">
      <button type="button" aria-pressed={filter === key} aria-describedby={id + key} onClick={() => setFilter(key)}>
        {label}<Info aria-hidden="true"/>
      </button>
      <span role="tooltip" id={id + key}>{recordHelp[key]}</span>
    </span>
  }
  return <>
    {(excluded || skipped) && <div role="group" aria-label="Filter records" className="report-outcomes">
      <button aria-pressed={filter === 'all'} onClick={() => setFilter('all')}>All</button>
      {skipped && filterButton('skipped', 'Skipped entries')}
      {excluded && filterButton('excluded', 'Excluded by rule')}
    </div>}
    <DataTable key={filter} label="Record counts" rows={filter === 'all' ? rows : rows.filter(row => row[filter] > 0)} className="conversion-counts"
    columns={[
      {label:'Source', value:row => row.source},
      {label:'Target', value:row => row.target},
      {label:'Input', value:row => row.input, filterable:false},
      {label:'Written', value:row => row.written, filterable:false},
      ...(excluded ? [{label:'Excluded', help:recordHelp.excluded, value:(row: RecordCount) => row.excluded, filterable:false}] : []),
      ...(skipped ? [{label:'Skipped', help:recordHelp.skipped, value:(row: RecordCount) => row.skipped, filterable:false}] : []),
      ...(notes ? [{label:'Note', value:(row: RecordCount) => row.note, filterable:false}] : []),
    ]}
    renderRow={row => <tr key={row.source + ':' + row.target}>
      <td>{row.source}</td><td>{row.target}</td>
      <td className="count">{format.format(row.input)}</td>
      <td className="count"><strong>{format.format(row.written)}</strong></td>
      {excluded && <td className="count">{format.format(row.excluded)}</td>}
      {skipped && <td className="count" data-status={row.skipped ? 'skipped' : undefined}>{format.format(row.skipped)}</td>}
      {notes && <td className="report-note" title={row.note?.includes('No source value')
        ? 'No value was available for ' + row.source + '. This can be expected for optional fields. It is not a failed terminology lookup.'
        : undefined}>{row.note?.replace('No source value', 'Source field empty or missing')}</td>}
    </tr>}
    empty="No records were processed."/>
  </>
}

function termExample(row: TerminologyAuditRow, conceptId?: number) {
  const raw = row.source_value == null ? undefined : String(row.source_value)
  const input = row.source_label || raw || row.lookup_query
  const query = row.lookup_query && row.lookup_query !== raw && row.lookup_query !== input ? row.lookup_query : undefined
  return {
    input,
    inputNote: [raw !== input && raw, query && 'Lookup: ' + query].filter(Boolean).join(' · '),
    output: conceptId ?? row.converted_term_id,
    outputNote: row.converted_term_label,
  }
}

const unmatched = new Set(['unresolved', 'ambiguous', 'ineligible', 'unassigned'])
const changed = new Set(['lost', 'mismatch', 'duplicate', 'changed'])
const flagged = new Set([...changed, 'left_blank', 'unmapped', 'missing', 'defaulted'])

function termNeedsReview(check: MappingCheck) {
  return unmatched.has(check.status) ||
    /^(spelling_variant_accepted|similarity_accepted|domain_label_similarity|source_fallback)$/.test(check.reason.replace(/^mapped_/, ''))
}

function needsReview(check: MappingCheck) {
  return check.kind === 'terminology' ? termNeedsReview(check) : flagged.has(check.status)
}

function isVisit(check: MappingCheck) {
  return check.kind === 'relationship' && (check.source.endsWith('.visit_occurrence_id') ||
    check.source.includes('._visit') || check.target.includes('._visit.'))
}

function sectionLabel(stage: ReportStage, section: Section) {
  if (section !== 'relationship') return sections[section].label
  const rows = stage.checks.filter(row => row.kind === 'relationship')
  if (rows.every(isVisit)) return 'Visit information'
  return rows.some(isVisit) ? 'People and visits' : 'Person IDs'
}

function relationshipHint(stage: ReportStage) {
  if (stage.stage === 'bff2pxf') {
    return 'Convert-Pheno omits its private _visit field when writing Phenopackets. Counts refer to entries with a visit link, not distinct visits.'
  }
  if (stage.checks.some(row => isVisit(row) && row.status === 'missing')) {
    const table = stage.stage === 'i2b22bff' ? 'VISIT_DIMENSION' :
      ['pcornet2bff','sentinel2bff'].includes(stage.stage) ? 'ENCOUNTER' : 'VISIT_OCCURRENCE'
    return 'Events without a matching visit keep their clinical data. For visit details, check the IDs in ' + table + '.'
  }
  return 'Each event or sample is checked separately. Several can belong to the same person or visit.'
}

// Failed lookups can share a field and a reason without sharing the term.
// Only split a complete group: a preview cannot give per-term totals.
function termGroups(indices: number[], decisions: TerminologyAuditRow[]) {
  const groups = new Map<string, number[]>()
  for (const index of indices) {
    const row = decisions[index]
    const key = JSON.stringify([row.source_value, row.source_label, row.lookup_query, row.converted_term_id])
    const group = groups.get(key)
    if (group) group.push(index)
    else groups.set(key, [index])
  }
  return [...groups.values()]
}

function CheckTable({stage, kind, details, examples, decisions, onReview, canAudit, review, reviewing}:
  StageProps & {kind: MappingCheck['kind']; review?: Review; reviewing: boolean}) {
  const [values, setValues] = useState(true)
  const totals = stage.counts[kind] || {}
  const total = Object.values(totals).reduce((a,b) => a+b, 0)
  const [status, setStatus] = useState(reviewing ? review?.filter ?? '' : '')
  const resolution = stage.resolution
  const terms = kind === 'terminology'
  const rows = stage.checks.flatMap((row, index) => {
    if (row.kind !== kind) return []
    if (status === 'review' ? !needsReview(row) : status && row.status !== status) return []
    const detail = details?.[index]
    const indices = detail?.decisions?.filter(i => decisions?.[i]) || []
    const split = terms && values && unmatched.has(row.status) && indices.length === row.count && indices.length > 1
    const groups = split && decisions ? termGroups(indices, decisions) : [indices]
    return groups.map(group => {
      const decision = decisions?.[group[0]]
      const example = decision ? termExample(decision, detail?.conceptId) : examples?.[index]
      return {...row, example, indices:group, index, count:split ? group.length : row.count,
        singleExample:terms && !split && row.count > 1}
    })
  })
  if (terms) rows.sort((a,b) => Number(termNeedsReview(b)) - Number(termNeedsReview(a)))
  const hasExamples = rows.some(row => row.example)
  const showTerms = terms && values && hasExamples
  const reason = (row: MappingCheck) => kind === 'terminology' ? decisionReason(row.reason) : row.reason
  return <>
    {kind === 'field' && <p className="report-hint">{totals.defaulted
      ? 'Defaulted means a placeholder replaced a missing value.'
      : 'Compare the source and target fields with a few records you know.'}</p>}
    {kind === 'relationship' && <p className="report-hint">{relationshipHint(stage)}</p>}
    {kind === 'terminology' && total > 0 && <p className="report-terms">
      {resolution?.attempted ? <><strong>{format.format(resolution.resolved)} of {format.format(resolution.attempted)}</strong> term occurrences resolved ({percent.format(resolution.resolved / resolution.attempted)}).
        {total > resolution.attempted ? ' Only lookups count towards this rate.' : null}</> :
        stage.stage === 'openehr2bff' ? 'Source codes and local identifiers. No OHDSI lookup in this step.' :
        'No vocabulary lookup in this step.'}
    </p>}
    <div role="group" aria-label="Filter by outcome" className="report-outcomes">
      <button aria-pressed={!status} onClick={() => setStatus('')}>All <b>{format.format(total)}</b></button>
      {review?.filter === 'review' && <button aria-pressed={status === 'review'} onClick={() => setStatus(status === 'review' ? '' : 'review')}>
        For review <b>{format.format(review.count)}</b>
      </button>}
      {Object.keys(totals).sort().map(key => <button key={key} aria-pressed={status === key}
        data-status={key} onClick={() => setStatus(status === key ? '' : key)}>
        {outcome(key)} <b>{format.format(totals[key])}</b>
      </button>)}
      {kind === 'terminology' && onReview && <button className="review-terms" onClick={() => onReview()}>
        <ListChecks aria-hidden="true"/>Review terms
      </button>}
    </div>
    {terms && rows.some(row => unmatched.has(row.status) && !row.example) && <p className="report-hint">
      {onReview ? 'Some terms are not linked to this report. Open Review terms to see the audit.'
        : canAudit ? 'Only counts were saved. Enable Create terminology audit and run the conversion again to see the terms.'
        : 'No example saved for some terms. Enable Keep field examples in Report before running again.'}
    </p>}
    {hasExamples && <label className="report-example-toggle">
      <input type="checkbox" checked={values} onChange={event => setValues(event.target.checked)}/>
      {terms && rows.some(row => row.indices.length) ? 'Show source terms' : 'Show one example per row'}
    </label>}
    <DataTable key={status + (showTerms ? ':terms' : '')} label={sectionLabel(stage,kind) + ' checked'} rows={rows}
      className="conversion-counts report-checks" columns={[
        {label:showTerms ? 'Source term' : 'Source',value:row => showTerms ? row.example?.input ?? row.source : row.source},
        {label:'Target',value:row => row.target},
        {label:'Outcome',value:row => outcome(row.status)}, {label:'Reason',value:reason},
        {label:'Count',value:row => row.count,filterable:false},
      ]}
      renderRow={row => <tr key={row.index + ':' + row.indices[0]}>
        <td>{!showTerms && row.source}{values && row.example && <div className="report-value">
          {row.singleExample && <small>One example from {format.format(row.count)} occurrences</small>}
          <strong>{row.example.input === '' ? '""' : row.example.input ?? 'No value'}</strong>
          {row.example.inputNote && <span>{row.example.inputNote}</span>}
        </div>}{showTerms && <span className="report-field-path">{row.source}</span>}</td>
        <td>{row.target}{values && row.example && <div className="report-value">
          <strong>{row.example.output === '' ? '""' : row.example.output ?? 'Not written'}</strong>
          {row.example.outputNote && <span>{row.example.outputNote}</span>}
        </div>}</td>
        <td><span className="check-status" data-status={row.status}>{outcome(row.status)}</span></td>
        <td>{reason(row)}
          {onReview && row.indices.length > 0 && <button type="button" className="report-review-link"
            aria-label={'Review ' + row.target + ': ' + (showTerms && row.example?.input ? row.example.input + ', ' : '') + reason(row)}
            onClick={() => onReview({check:{...stage.checks[row.index],count:row.count}, decisions:row.indices})}>
            Review {row.indices.length === 1 ? 'term' : 'terms'} <ArrowRight aria-hidden="true"/>
          </button>}
        </td>
        <td className="count">{format.format(row.count)}</td>
      </tr>}/>
  </>
}

type Review = {label: string; count: number; filter?: string}
type Finding = { text: string; action?: string; discrepancy?: boolean }

function summary(stage: ReportStage, section: Section): Finding {
  if (section === 'records') {
    const skipped = stage.records.reduce((n, row) => n + row.skipped, 0)
    const excluded = stage.records.reduce((n, row) => n + row.excluded, 0)
    const findings = [skipped && format.format(skipped) + ' skipped',
      excluded && format.format(excluded) + ' excluded by mapping rules'].filter(Boolean)
    const omittedEvents = stage.records.some(row => row.source === 'Person fragments') &&
      stage.records.some(row => row.target !== 'individuals' && row.excluded)
    return {
      text: findings.join(' · ') || (stage.records.length ? 'No entries skipped or excluded' : 'No records reported'),
      action: skipped ? 'Check skipped entries' : omittedEvents ? 'Turn off streaming to keep all events' : undefined,
    }
  }

  const totals = stage.counts[section] || {}
  if (section === 'terminology') {
    const {resolution} = stage
    const findings = [
      resolution?.attempted && format.format(resolution.resolved) + ' of ' + count(resolution.attempted, 'lookup') + ' matched',
      totals.unassigned && format.format(totals.unassigned) + ' without an assignment',
      !resolution && totals.derived_id && count(totals.derived_id, 'local ID'),
      !resolution && totals.source_code && count(totals.source_code, 'source code'),
      !resolution && totals.label_only && count(totals.label_only, 'label without a code', 'labels without codes'),
      !resolution && totals.assigned && format.format(totals.assigned) + ' assigned directly',
    ].filter(Boolean)
    const failed = Object.keys(totals).some(key => totals[key] && unmatched.has(key))
    const uncertain = stage.checks.some(row => row.kind === 'terminology' && termNeedsReview(row))
    return {
      text: findings.join(' · ') || 'No vocabulary lookup',
      action: failed ? 'Check unmatched terms' : uncertain ? 'Confirm suggested matches' : undefined,
    }
  }

  const issues = [...flagged].filter(key => totals[key] > 0)
  const total = Object.values(totals).reduce((a,b) => a + b, 0)
  const discrepancy = issues.some(key => changed.has(key))
  const text = issues.map(key => format.format(totals[key]) + ' ' + outcome(key).toLowerCase()).join(' · ')
  if (section === 'relationship') {
    if (stage.stage === 'bff2pxf' && totals.unmapped === total) {
      return {text:count(total, 'visit link') + ' not retained in Phenopackets'}
    }
    // A missing visit can leave the event intact. A missing person can drop the event.
    const visits = stage.checks.filter(isVisit)
    const missingVisits = visits.reduce((n,row) => n + (row.status === 'missing' ? row.count : 0), 0)
    if (issues.length === 1 && missingVisits > 0 && missingVisits === totals.missing) {
      return {
        text: count(missingVisits, 'event') + ' without visit context',
        action: visits.some(row => row.status === 'linked') ? 'Check visit IDs' : undefined,
      }
    }
    const missingPerson = stage.checks.some(row => row.kind === 'relationship' && row.status === 'missing'
      && row.source.endsWith('.person_id'))
    if (text) return {text, discrepancy, action: missingPerson ? 'Check IDs against PERSON' : 'Compare record IDs'}
    const visitIds = visits.reduce((n,row) => n + row.count, 0)
    const linked = stage.checks.filter(row => row.kind === 'relationship' && !isVisit(row) && row.status === 'linked')
    const samples = linked.filter(row => row.target.endsWith('biosamples.individualId')).reduce((n,row) => n + row.count, 0)
    const events = linked.reduce((n,row) => n + row.count, 0) - samples
    const subjects = [events && count(events, 'event'), samples && count(samples, 'biosample')].filter(Boolean)
    const findings = [
      subjects.length && subjects.join(' and ') + (events + samples === 1 ? ' has' : ' have') + ' the expected person ID',
      visitIds && count(visitIds, 'visit ID') + ' checked',
      totals.excluded && format.format(totals.excluded) + ' excluded by rule',
    ]
    return {text:findings.filter(Boolean).join(' · ') || count(total, 'ID') + ' checked'}
  }
  const sourceIds = totals.source_id_used && count(totals.source_id_used, 'source ID used', 'source IDs used')
  const findings = [text, sourceIds].filter(Boolean).join(' · ')
  return {
    text: findings || (totals.source_only ? format.format(totals.source_only) + ' kept in source fields only' : count(total, 'value') + ' checked'),
    discrepancy, action: !text ? undefined : totals.left_blank ? 'Check blank source fields'
      : issues.length === 1 && totals.defaulted ? 'Check default values' : 'Compare source and output',
  }
}

// Count occurrences within one step, never distinct patients or terms.
function reviewFor(stage: ReportStage, section: Section): Review {
  if (section === 'records') {
    const skipped = stage.records.reduce((n, row) => n + row.skipped, 0)
    return {count:skipped, label:skipped ? count(skipped, 'skipped entry', 'skipped entries') : 'Events omitted in streaming'}
  }
  const rows = stage.checks.filter(row => row.kind === section && needsReview(row))
  const n = rows.reduce((sum, row) => sum + row.count, 0)
  const totals = stage.counts[section] || {}
  const total = Object.values(totals).reduce((a,b) => a+b, 0)
  // A suggested match can have the same status as an exact match.
  const status = rows[0]?.status
  const single = status && rows.every(row => row.status === status)
  const filter = single && totals[status] === n ? status : n && n < total ? 'review' : undefined
  let unit = {field:'field value', terminology:'term occurrence', relationship:'ID check'}[section]
  if (section === 'terminology') {
    if (rows.every(row => row.status === 'unresolved')) unit = 'unmatched lookup'
    else if (rows.every(row => !unmatched.has(row.status))) unit = 'suggested match'
  } else if (single && section === 'field') {
    unit = status === 'left_blank' ? 'blank value' : outcome(status).toLowerCase() + ' value'
  } else if (single && status === 'missing') unit = 'missing ID'
  const label = unit === 'suggested match' ? count(n, unit, 'suggested matches') : count(n, unit)
  return {count:n, label:n ? label : sectionLabel(stage, section), filter}
}

function stageRows(stage: ReportStage) {
  return (Object.keys(sections) as Section[]).filter(section => section === 'records' || stage.counts[section])
    .map(section => {
      const finding = summary(stage, section)
      const id = stage.stage + ':' + section
      const review = finding.action ? reviewFor(stage, section) : undefined
      return {id, section, finding, review}
    })
}

type Expansion = {review: boolean; key: number}

function ReportRow({item, stage, expanded, onToggle, ...props}: StageProps & {
  item: ReturnType<typeof stageRows>[number]; expanded?: Expansion; onToggle: () => void
}) {
  const {section, finding, review} = item
  const toggle = useRef<HTMLButtonElement>(null)
  const id = useId()
  const label = sectionLabel(stage, section)
  const Icon = sections[section].icon
  const rate = section === 'terminology' && stage.resolution?.attempted
    ? stage.resolution.resolved / stage.resolution.attempted : undefined
  useLayoutEffect(() => {
    if (expanded?.review) {
      toggle.current?.focus({preventScroll:true})
      toggle.current?.scrollIntoView?.({block:'start'})
    } else if (expanded) toggle.current?.parentElement?.scrollIntoView?.({block:'nearest'})
  }, [expanded])
  return <div className="report-row">
    <button ref={toggle} className="report-toggle" aria-expanded={!!expanded} aria-label={label}
      aria-describedby={[id + '-priority', id, finding.action && id + '-action'].filter(Boolean).join(' ')}
      onClick={onToggle}>
      <span className="report-category"><Icon aria-hidden="true"/>{label}</span>
      <span id={id + '-priority'} className="report-priority"
        data-level={finding.discrepancy ? 'discrepancy' : finding.action ? 'review' : 'info'}>
        {finding.action ? <><TriangleAlert aria-hidden="true"/>Review</> : <><Info aria-hidden="true"/>Info</>}
      </span>
      <span className="report-finding">
        <span id={id}>{finding.text}</span>
        {rate !== undefined && <span className="report-rate" aria-hidden="true">
          <span><span style={{width:rate * 100 + '%'}}/></span>{percent.format(rate)}
        </span>}
      </span>
      {finding.action && <span id={id + '-action'} className="report-action">{finding.action}</span>}
      <ChevronDown aria-hidden="true"/>
    </button>
    {expanded && <div key={expanded.key} className="report-detail">
      {section === 'records' ? <RecordTable rows={stage.records}/> :
        <CheckTable stage={stage} kind={section} review={review} reviewing={expanded.review} {...props}/>}
    </div>}
  </div>
}

export default function ConversionReport({report, routes, onSave, onReview, details, decisions, examplesFor}: Props) {
  const [examples, setExamples] = useState<ReportExamples>()
  const [exampleError, setExampleError] = useState(false)
  const [expanded, setExpanded] = useState<Record<string, Expansion | undefined>>({})
  function expand(id: string, review: boolean) {
    // Reopening a shortcut resets any table filters left from the previous visit.
    setExpanded(prev => ({...prev, [id]:!review && prev[id] ? undefined : {review, key:(prev[id]?.key ?? 0) + 1}}))
  }
  useEffect(() => {
    if (!examplesFor) return
    let active = true
    getReportExamples(examplesFor).then(data => {
      if (active) setExamples(data)
    }).catch(() => { if (active) setExampleError(true) })
    return () => { active = false }
  }, [examplesFor])
  const limits = report.stages.flatMap(item => Object.entries(item.truncated || {}))
  const steps = report.stages.map((stage, index) => ({
    stage, step:report.stages.length > 1 ? index + 1 : undefined, rows:stageRows(stage),
  }))
  const shortcuts = steps.flatMap(({step, rows}) => rows.filter(row => row.review).map(row =>
    <button key={row.id} type="button" onClick={() => expand(row.id, true)}>
      {step && <span>Step {step}:</span>} {row.review?.label} <ArrowRight aria-hidden="true"/>
    </button>))
  // Only the last step that wrote terminology decisions owns the audit file.
  const auditStage = report.stages.find(item => Object.values(details?.[item.stage] || {}).some(row => row.decisions?.length))
    ?? report.stages.filter(item => item.counts.terminology).at(-1)
  return <section className="conversion-report">
    <div className="pane-heading">
      <h1>Conversion report</h1>
      {onSave && <button onClick={onSave} title="Save counts and reasons without field examples"><Save aria-hidden="true"/>Save JSON...</button>}
    </div>
    {limits.length > 0 && <p className="preview-notice">
      Partial results. Processing limit reached: {limits
        .map(([source, limit]) => source + ' (' + format.format(limit) + ')').join(', ')}.
    </p>}
    {exampleError && <p role="alert">Could not load field examples. The counts are still available.</p>}
    {shortcuts.length > 0 && <div role="group" aria-label="Review first" className="report-shortcuts">
      <strong><ListChecks aria-hidden="true"/>Review first</strong>{shortcuts}
    </div>}
    {steps.map(({stage, step, rows}) => {
      const route = routes?.get(stage.stage)
      const name = route?.label || stage.stage
      return <section key={stage.stage} className="report-stage" data-stage={stage.stage} aria-label={step ? step + '. ' + name : name}>
        {step && <span className="report-step" aria-hidden="true">{step}</span>}
        <header data-step={step}><RecordFlow rows={stage.records} route={route} name={name}/></header>
        {(stage.omop?.inputVersion || stage.omop?.outputVersion || stage.beacon) &&
          <p className="report-versions">
            {stage.beacon && 'inputVersionSource' in stage.beacon && <BeaconInputVersion input={stage.beacon}/>}
            {stage.omop?.inputVersion && <span>OMOP input: {stage.omop.declaredInputVersion ?? 'version not declared'}
              {stage.omop.inputVersion !== stage.omop.declaredInputVersion && ' (read as ' + stage.omop.inputVersion + ')'}</span>}
            {stage.omop?.outputVersion && <span>OMOP output: {stage.omop.outputVersion}</span>}
            {stage.beacon && 'outputVersion' in stage.beacon && <span>Beacon output: {stage.beacon.outputVersion}</span>}
          </p>}
        {report.stages.length === 1 && stage.stage !== report.conversion && <p>Only this step was checked.</p>}
        {rows.map(item =>
          <ReportRow key={item.id} item={item} stage={stage} expanded={expanded[item.id]} onToggle={() => expand(item.id, false)}
            details={details?.[stage.stage]} examples={examples?.[stage.stage]} decisions={decisions}
            canAudit={stage === auditStage && routes?.get(report.conversion)?.options.some(o => o.name === 'term_audit')}
            onReview={stage === auditStage ? onReview : undefined}/>)}
      </section>
    })}
  </section>
}
