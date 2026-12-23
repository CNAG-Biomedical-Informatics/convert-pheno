import { useMemo, useState } from 'react'
import { Table2, Braces, Search, ListTree, Network, Database, ChartNoAxesColumn } from 'lucide-react'
import { readSample } from '../sample'
import ColumnProfile from './ColumnProfile'
import DataTable from './DataTable'
import type { Preview } from '../types'
import CopyButton from './CopyButton'
import RecordView from './RecordView'

export type Inspection = { name: string; value: unknown; conceptId?: string; source?: string; row?: number }
export function conceptIdFor(field: string, value: unknown, fields: string[]): string | undefined {
  if (!fields.includes(field.toLowerCase()) || (typeof value !== 'string' && typeof value !== 'number')) return
  const text = String(value).trim()
  if (/^\d{1,10}$/.test(text) && Number(text) <= 2147483647) return String(Number(text))
}
export default function DataView({ preview, onInspect, conceptFields = [], source, separator, onMapping }: {
  preview: Preview; onInspect: (value: Inspection) => void; conceptFields?: string[]; source?: string
  separator?: string; onMapping?: (field: string) => void
}) {
  const [view, setView] = useState<'table' | 'profile' | 'text' | 'records' | 'diagram'>('table')
  const [query, setQuery] = useState('')
  const [start, setStart] = useState(0)
  const [selectedColumn, setSelectedColumn] = useState<string>()
  // Polling run status should not reparse a large table on every tick.
  const sample = useMemo(() => readSample(preview, separator), [preview, separator])
  const {rows} = sample
  const pageSize = 40
  const offset = start < sample.fields.length ? start : 0
  const fields = sample.fields.slice(offset, offset + pageSize)
  function showColumn(name: string) {
    setStart(Math.floor(sample.fields.indexOf(name) / pageSize) * pageSize)
    setSelectedColumn(name)
    setQuery('')
    setView('table')
  }
  const shown = rows.map((row, index) => ({row, index})).filter(({row}) => !query || JSON.stringify(row).toLowerCase().includes(query.toLowerCase()))
  return <div className="data-view">
    <div className="viewer-toolbar">
      <button aria-pressed={view === 'table' && rows.length > 0} disabled={!rows.length} onClick={() => setView('table')}><Table2 aria-hidden="true" />Table</button>
      {rows.length > 0 && preview.kind !== 'csv' && preview.kind !== 'tsv' && <>
        <button aria-pressed={view === 'records'} onClick={() => setView('records')}><ListTree aria-hidden="true"/>Records</button>
        <button aria-pressed={view === 'diagram'} onClick={() => setView('diagram')}><Network aria-hidden="true"/>Diagram</button>
      </>}
      {rows.length > 0 && <button aria-pressed={view === 'profile'} onClick={() => setView('profile')}><ChartNoAxesColumn aria-hidden="true" />Column summary</button>}
      <button aria-pressed={view === 'text' || !rows.length} onClick={() => setView('text')}><Braces aria-hidden="true" />Text / JSON</button>
      {view === 'table' && rows.length > 0 && <label className="preview-search"><Search aria-hidden="true" /><input aria-label="Filter preview rows" placeholder="Find in loaded rows" value={query} onChange={(event) => setQuery(event.target.value)} /></label>}
      {(view === 'text' || !rows.length) && <CopyButton text={preview.text} label={preview.truncated ? 'Copy partial preview text (not the complete file)' : 'Copy text / JSON'} />}
    </div>
    {sample.note && <p className="preview-notice">{sample.note}</p>}
    {view === 'table' && sample.fields.length > pageSize && <div className="preview-pages">
      <button disabled={!offset} onClick={() => setStart(offset - pageSize)}>Previous columns</button>
      {offset + 1} to {offset + fields.length} of {sample.fields.length}
      <button disabled={offset + pageSize >= sample.fields.length} onClick={() => setStart(offset + pageSize)}>Next columns</button>
    </div>}
    {(view === 'records' || view === 'diagram') && rows.length ? <div className="data-scroll">
      <RecordView records={rows} diagram={view === 'diagram'}/></div> :
      view === 'profile' && rows.length ? <ColumnProfile sample={sample} onMapping={onMapping} onViewColumn={showColumn} /> :
      view === 'table' && rows.length ? <DataTable label="Preview rows" scrollClass="data-scroll" rows={shown}
        focusColumn={selectedColumn === undefined ? undefined : 'field:' + selectedColumn}
        key={offset} filter={query} empty="No loaded records match this search."
        columns={[{label:'#', key:'row-number',value:item=>item.index, filterable:false},
          ...fields.map(field => ({label:field, key:'field:'+field, value:({row}: typeof shown[number])=>Object.hasOwn(row,field) ? row[field] : null}))]}
        renderRow={({row, index}) => <tr key={index}><td>{index + 1}</td>{fields.map((field) => {
          const value = Object.hasOwn(row, field) ? row[field] : undefined
          const conceptId = conceptIdFor(field, value, conceptFields)
          return <td key={field} className={selectedColumn === field ? 'selected-column' : undefined}>
          <button className={`cell-value${conceptId !== undefined ? ' concept-cell' : ''}`} title={conceptId !== undefined ? `Look up OMOP concept ${conceptId}` : undefined} onClick={() => onInspect({ name: field, value, conceptId, source, row: index + 1 })}>
            {conceptId !== undefined && <Database aria-hidden="true" />}
            {value && typeof value === 'object' ? <><ListTree aria-hidden="true" />{`View details${Array.isArray(value) ? ` (${value.length})` : ''}`}</> : String(value ?? '').slice(0, 160)}
          </button></td>})}</tr>}/>
        : <div className="data-scroll"><pre>{preview.text}</pre></div>}
    <p className="preview-caption">{preview.previewNote || (preview.truncated ? 'Partial preview: first 256 KiB. Open the original file for the complete data.' : rows.length ? `Preview contains ${rows.length} records (up to 100).` : 'Text preview.')}
      {sample.limited && rows.length>0 && view==='table' && ` Sorting and filtering cover only the ${rows.length} loaded rows.`}
      {query && view === 'table' && ` ${shown.length} match the current filter.`}</p>
  </div>
}
