import { ACTIONS, ACTIONABLE, auditDestinations, fieldLabel } from './terminology'
import type { Conversion, Job, ReportStage, TerminologyAuditRow } from './types'

export function referenceRun(current: Job, candidates: Job[]) {
  const completed = candidates.filter(job => job.status === 'completed')
  const same = completed.filter(job => job.conversion === current.conversion)
  return same.find(job => job.id === current.reviewOf) ??
    same.find(job => job.created <= current.created) ?? same[0] ?? completed[0] ?? candidates[0]
}

type Value = number | string | undefined
export type Metric = {
  label: string
  a: Value
  b: Value
  unit?: 'bytes' | 'percent'
  detail?: string
}
export type Group = {title:string; rows:Metric[]}

function keys(a: object = {}, b: object = {}) {
  return [...new Set([...Object.keys(a), ...Object.keys(b)])]
}

function setting(value: unknown): string | undefined {
  if (value == null) return undefined
  if (typeof value === 'boolean') return value ? 'On' : 'Off'
  if (value === '\t') return 'Tab'
  if (value === ' ') return 'Space'
  if (Array.isArray(value)) return value.join(', ') || 'None'
  return String(value) || 'Empty'
}

function stageMetrics(a?: ReportStage, b?: ReportStage) {
  const rows: Metric[] = []
  const rate = (stage?: ReportStage) => stage?.resolution?.attempted
    ? 100 * stage.resolution.resolved / stage.resolution.attempted : undefined
  const count = (stage: ReportStage | undefined, key: 'skipped' | 'excluded') =>
    stage?.records.reduce((sum, record) => sum + record[key], 0)
  if (a?.resolution || b?.resolution) {
    rows.push({label:'Lookup match rate', a:rate(a), b:rate(b), unit:'percent'},
      {label:'Lookups attempted', a:a?.resolution?.attempted, b:b?.resolution?.attempted},
      {label:'Lookups matched', a:a?.resolution?.resolved, b:b?.resolution?.resolved})
  }
  for (const key of ['skipped', 'excluded'] as const) {
    if (count(a,key) || count(b,key)) rows.push({label:key === 'skipped' ? 'Skipped entries' : 'Excluded by rule',
      a:count(a,key), b:count(b,key)})
  }
  // Compare each source/target pair independently. Events and people cannot be added.
  const index = (stage?: ReportStage) => new Map(stage?.records.map(row => [JSON.stringify([row.source,row.target]),row]))
  const left = index(a), right = index(b)
  for (const [key, record] of new Map([...left, ...right])) {
    rows.push({label:record.target, detail:'Written from ' + record.source, a:left.get(key)?.written, b:right.get(key)?.written})
  }
  return rows
}

export function comparisonGroups(a: Job, b: Job, routes: ReadonlyMap<string, Conversion>) {
  const groups: Group[] = []
  const left = a.result, right = b.result
  const auditA = left?.meta.terminologyAudit, auditB = right?.meta.terminologyAudit
  const actions = ACTIONS.filter(({action}) => auditA?.counts[action] || auditB?.counts[action])
  const toReview = (audit: typeof auditA) => audit &&
    [...ACTIONABLE].reduce((sum, action) => sum + (audit.counts[action] ?? 0), 0)
  const overview: Metric[] = [
    {label:'Output files', a:left?.artifacts.length, b:right?.artifacts.length},
    {label:'Warnings', a:left?.warnings.length, b:right?.warnings.length},
  ]
  if (left?.meta.outputVersion || right?.meta.outputVersion) {
    overview.unshift({label:'Output version used', a:left?.meta.outputVersion, b:right?.meta.outputVersion})
  }
  if (auditA || auditB) overview.push({label:'Decisions to review', a:toReview(auditA), b:toReview(auditB)})
  if (left || right) groups.push({title:'Results', rows:overview})
  if (actions.length) groups.push({title:'Terminology review', rows:actions.map(({action,label}) => ({
    label, a:auditA && (auditA.counts[action] ?? 0), b:auditB && (auditB.counts[action] ?? 0),
  }))})

  const stagesA = left?.meta.conversionReport?.stages ?? []
  const stagesB = right?.meta.conversionReport?.stages ?? []
  for (const step of new Set([...stagesA,...stagesB].map(item => item.stage))) {
    const rows = stageMetrics(stagesA.find(s => s.stage === step), stagesB.find(s => s.stage === step))
    if (rows.length) groups.push({title:routes.get(step)?.label ?? step, rows})
  }

  const settings: Metric[] = []
  if (a.engineVersion || b.engineVersion) settings.push({label:'Engine version', a:a.engineVersion, b:b.engineVersion})
  for (const name of keys(a.output,b.output)) {
    settings.push({label:fieldLabel(name), a:setting(a.output[name]), b:setting(b.output[name])})
  }
  const options = [...(routes.get(a.conversion)?.options ?? []), ...(routes.get(b.conversion)?.options ?? [])]
  for (const name of keys(a.options,b.options)) {
    settings.push({label:options.find(item => item.name === name)?.label ?? fieldLabel(name),
      a:setting(a.options[name]), b:setting(b.options[name])})
  }
  if (settings.length) groups.push({title:'Settings', rows:settings})
  const filesA = new Map(left?.artifacts.map(file => [file.filename,file.bytes]))
  const filesB = new Map(right?.artifacts.map(file => [file.filename,file.bytes]))
  if (filesA.size || filesB.size) groups.push({title:'Output file sizes',
    rows:[...new Set([...filesA.keys(),...filesB.keys()])].map(label => ({
      label, a:filesA.get(label), b:filesB.get(label), unit:'bytes',
    }))})
  return groups
}

// Roles may arrive in any order. Keep the order of files within each role:
// a changed row order makes row-by-row comparisons unsafe.
function signatures(job: Job) {
  const files = job.fingerprints ?? []
  return {
    input: files.length && files.length === job.sources.length
      ? files.filter(file => file.role !== 'mapping').sort((a,b)=>a.role.localeCompare(b.role))
        .map(file => file.role + ':' + file.sha256).join() : undefined,
    mapping: files.find(file => file.role === 'mapping')?.sha256,
  }
}

export function inputComparison(a: Job, b: Job) {
  const left = signatures(a), right = signatures(b)
  const notes = [!left.input || !right.input ? 'Input contents not verified'
    : left.input === right.input ? 'Same input data' : 'Different input data']
  if (left.mapping && right.mapping) notes.push(left.mapping === right.mapping ? 'Same mapping' : 'Different mappings')
  else if (left.mapping || right.mapping) notes.push('Mapping recorded for ' + (left.mapping ? 'A' : 'B') + ' only')
  return notes
}

function decisions(job: Job) {
  const meta = job.result?.meta
  const targets = auditDestinations(job)
  const byInput = new Map<string,TerminologyAuditRow | null>()
  meta?.terminologyAudit?.rows.forEach(row=>{
    if (!row.source_field || (row.row==null && !row.source_record)) return
    // At follow-up visits a blank raw cell may inherit its baseline label.
    // Older lookup audits substitute the query in that cell, while a saved
    // term leaves it empty. Compare the effective value on the same row.
    const key = JSON.stringify([row.row,row.source_record,row.source_field,row.source_label ?? row.source_value,row.ontology,targets.get(row)])
    // Never pair multiple decisions for the same occurrence by their order
    // in the audit: the preview is regrouped by review action.
    byInput.set(key,byInput.has(key) ? null : row)
  })
  return byInput
}

function outcome(row:TerminologyAuditRow) {
  return [row.converted_term_id,row.converted_term_label,row.review_action,row.decision_reason,
    row.lookup_resolution,row.lookup_query,row.lookup_column]
}

export function changedTerms(a:Job,b:Job) {
  const input = signatures(a).input
  if (!input || input!==signatures(b).input || a.conversion!==b.conversion ||
    !a.result?.meta.terminologyAudit || !b.result?.meta.terminologyAudit) return []
  const changes = new Map<string,{key:string; before:TerminologyAuditRow; after:TerminologyAuditRow; count:number}>()
  const right = decisions(b)
  for (const [identity,before] of decisions(a)) {
    const after = right.get(identity)
    if (!before || !after) continue
    const from = outcome(before), to = outcome(after)
    if (JSON.stringify(from)===JSON.stringify(to)) continue
    const key = JSON.stringify([before.source_field,before.source_label ?? before.source_value,before.ontology,from,to])
    const group = changes.get(key)
    if (group) group.count++
    else changes.set(key,{key,before,after,count:1})
  }
  return [...changes.values()]
}
