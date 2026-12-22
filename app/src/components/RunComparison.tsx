import { useState } from 'react'
import { ArrowLeftRight, ChartBar, ChevronDown, CodeXml, ListFilter, TriangleAlert } from 'lucide-react'
import { changedTerms, comparisonGroups, inputComparison, referenceRun, type Metric } from '../runComparison'
import { actionMetadata, decisionReason } from '../terminology'
import type { Conversion, Job, TerminologyAuditRow } from '../types'
import DataTable from './DataTable'
import './runComparison.css'

type Props = {
  current: Job
  jobs: Job[]
  routes: ReadonlyMap<string, Conversion>
  reference?: string
  onChoose: (reference: string, selected: string) => void
}

const number = new Intl.NumberFormat(undefined, {maximumFractionDigits:2})
const stamp = new Intl.DateTimeFormat(undefined, {dateStyle:'medium',timeStyle:'medium'})
function formatted(n: number, unit: Metric['unit']) {
  if (unit === 'percent') return number.format(n) + '%'
  if (unit !== 'bytes') return number.format(n)
  const scale = n < 1024 ? 0 : n < 1024 ** 2 ? 1 : n < 1024 ** 3 ? 2 : 3
  return number.format(n / 1024 ** scale) + ' ' + ['B','KiB','MiB','GiB'][scale]
}

function delta({a,b,unit}:Metric) {
  if (a === undefined || b === undefined) return null
  if (a === b) return '='
  if (typeof a !== 'number' || typeof b !== 'number') return 'Changed'
  const diff = Math.abs(b-a)
  const value = unit === 'percent' ? (diff < 0.01 ? '<0.01' : number.format(diff)) + ' pts' : formatted(diff,unit)
  return (b > a ? '+' : '-') + value
}

function Measure({metric, side}:{metric: Metric; side: 'a' | 'b'}) {
  const value = metric[side]
  if (value === undefined) return <td className="compare-missing">Not recorded</td>
  if (typeof value !== 'number') return <td>{value}</td>
  const max = metric.unit === 'percent' ? 100 : Math.max(Number(metric.a ?? 0),Number(metric.b ?? 0),1)
  return <td className={'measure run-' + side} title={metric.unit === 'bytes' ? number.format(value) + ' bytes' : undefined}>
    <span><i aria-hidden="true" style={{width:100 * value / max + '%'}}/>{formatted(value,metric.unit)}</span>
  </td>
}

function Raw({job}: {job:Job}) {
  return <pre>{JSON.stringify({
    options:job.options, entities:job.output, outputs:job.result?.artifacts.map(file => file.filename),
    outputVersion:job.result?.meta.outputVersion,
    terminology:job.result?.meta.terminologyAudit?.counts,
  },null,2)}</pre>
}

function partial(job:Job) {
  return job.result?.meta.conversionReport?.stages.some(step => Object.keys(step.truncated ?? {}).length)
}

function decisionLabel(row:TerminologyAuditRow) {
  return [row.converted_term_label,row.converted_term_id].filter(Boolean).join(' · ') || actionMetadata(row.review_action).shortLabel
}

function Decision({row}:{row:TerminologyAuditRow}) {
  return <td>
    <strong>{decisionLabel(row)}</strong>
    <small>{row.lookup_resolution==='direct_term' ? 'Saved term' : decisionReason(row.decision_reason)}
      {row.lookup_query && ' · '+row.lookup_query}</small>
  </td>
}

function TermChanges({a,b}:{a:Job;b:Job}) {
  const rows = changedTerms(a,b)
  const preview = a.result?.meta.terminologyAudit?.truncated || b.result?.meta.terminologyAudit?.truncated
  const reviewed = b.reviewOf===a.id || a.reviewOf===b.id
  if (!rows.length) return reviewed && preview ? <p className="muted">No changed terms could be paired in both previews. Check the full audits.</p> : null
  return <details className="compare-terms" open={reviewed || rows.length<=3}>
    <summary>Terminology changes ({rows.length}){preview && ' · preview'}</summary>
    {preview && <p className="muted">Only occurrences present in both previews are compared. Totals below cover the full runs.</p>}
    <DataTable label="Terminology changes" rows={rows}
      columns={[
        {label:'Source', value:row=>row.before.source_field},
        {label:'A · Reference',value:row=>decisionLabel(row.before)},
        {label:'B · Selected',value:row=>decisionLabel(row.after)},
        {label:'Occurrences',value:row=>row.count},
      ]}
      renderRow={({key,before,after,count})=><tr key={key}>
        <td><strong>{before.source_label || before.source_value}</strong><small>{before.source_field} · {before.ontology}</small></td>
        <Decision row={before}/><Decision row={after}/><td>{count.toLocaleString()}</td>
      </tr>}/>
  </details>
}

export default function RunComparison({current, jobs, routes, reference, onChoose}:Props) {
  const [raw,setRaw] = useState(false)
  const [changesOnly,setChangesOnly] = useState(false)
  const sorted = [...jobs].sort((a,b) => b.created - a.created)
  const candidates = sorted.filter(job => job.id !== current.id)
  const a = candidates.find(job => job.id === reference) ?? referenceRun(current, candidates)
  const b = current
  if (!a) return null
  const sameRoute = a.conversion === b.conversion
  const compare = sameRoute && !!a.result && !!b.result
  const groups = raw ? [] : comparisonGroups(a,b,routes)
  const visible = groups.map(group => ({...group,rows:group.rows.filter(row =>
    !compare || !changesOnly || row.a !== row.b)})).filter(group => group.rows.length)
  const route = (job:Job) => routes.get(job.conversion)?.label ?? job.conversion
  const date = (job:Job) => stamp.format(job.created * 1000)
  const notices = []
  if (!sameRoute) notices.push('Different conversions. Changes are shown only for the same conversion.')
  if (partial(a) || partial(b)) notices.push('Partial results: a processing limit was reached.')
  if (compare && !!a.result?.meta.conversionReport !== !!b.result?.meta.conversionReport) {
    notices.push('Only one run has a conversion report.')
  }
  if (compare && !!a.result?.meta.terminologyAudit !== !!b.result?.meta.terminologyAudit) {
    notices.push('Only one run has a terminology review.')
  }

  function picker(job:Job, side:'a'|'b') {
    const first = side === 'a'
    const mapping = job.fingerprints?.find(file => file.role === 'mapping')?.filename
    const names = job.sources.filter(name => name !== mapping).sort()
    if (mapping) names.push(/^[0-9a-f]{40}\.yaml$/.test(mapping) ? 'Edited mapping' : mapping)
    return <div className={'compare-picker run-' + side}>
      <div><b>{side.toUpperCase()}</b>
        <span>{route(job)}</span><ChevronDown aria-hidden="true"/>
        <select aria-label={first ? 'Comparison run' : 'Selected run'} value={job.id}
          onChange={event => first ? onChoose(event.target.value,b.id) : onChoose(a.id,event.target.value)}>
          {sorted.filter(item => item.id !== (first ? b.id : a.id)).map(item =>
            <option key={item.id} value={item.id}>{route(item)} · {date(item)} · {item.id.slice(0,6)} · {item.status}</option>)}
        </select>
      </div>
      <small>{date(job)} · {job.id.slice(0,6)}</small>
      {job.status !== 'completed' && <span className={'run-state ' + job.status}>{job.status}</span>}
      {names.length > 0 && <small title={job.sources.join('\n')}>{names.join(' · ')}</small>}
    </div>
  }

  return <section className="compare-pane">
    <div className="pane-heading">
      <h1>Compare runs</h1>
      <div className="viewer-toolbar" role="group" aria-label="Comparison view">
        <button aria-pressed={!raw} onClick={() => setRaw(false)}><ChartBar/>Visual</button>
        <button aria-pressed={raw} onClick={() => setRaw(true)}><CodeXml/>Raw</button>
      </div>
    </div>
    <div className="compare-pair">
      {picker(a,'a')}
      <button title="Swap runs" aria-label="Swap runs" onClick={() => onChoose(b.id,a.id)}><ArrowLeftRight/></button>
      {picker(b,'b')}
    </div>
    {raw ? <div className="compare-raw"><Raw job={a}/><Raw job={b}/></div> : <>
      <div className="compare-tools">
        <span>{inputComparison(a,b).join(' · ')}</span>
        {compare && <button aria-pressed={changesOnly} onClick={()=>setChangesOnly(!changesOnly)}>
          <ListFilter/>Differences only
        </button>}
      </div>
      {notices.length > 0 && <p className="compare-notice"><TriangleAlert/>{notices.join(' ')}</p>}
      {compare && <TermChanges key={a.id+':'+b.id} a={a} b={b}/>}
      {visible.length ? <table aria-label="Run comparison">
        <thead><tr>
          <th scope="col">Measure</th>
          <th scope="col" className="run-a">A · Reference</th>
          <th scope="col" className="run-b">B · Selected</th>
          {compare && <th scope="col">Change (B - A)</th>}
        </tr></thead>
        {visible.map(({title,rows}) => <tbody key={title}>
          <tr><th scope="rowgroup" colSpan={compare ? 4 : 3}>{title}</th></tr>
          {rows.map(metric => <tr key={JSON.stringify([metric.label,metric.detail])}
            className={compare && metric.a === metric.b ? 'unchanged' : undefined}>
            <th scope="row">{metric.label}{metric.detail && <small>{metric.detail}</small>}</th>
            <Measure metric={metric} side="a"/>
            <Measure metric={metric} side="b"/>
            {compare && <td className="compare-delta"
              title={metric.unit === 'percent' ? 'Difference in percentage points' : undefined}>
              {metric.a !== undefined && metric.b !== undefined && <span>{delta(metric)}</span>}
            </td>}
          </tr>)}
        </tbody>)}
      </table> : <p role="status">{groups.length ? 'No differences in the recorded measures.' : 'No results or settings to compare yet.'}</p>}
      <p className="muted">Matching counts and file sizes do not mean the records are identical.</p>
    </>}
  </section>
}
