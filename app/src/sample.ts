import Papa from 'papaparse'
import type {Preview} from './types'

export type Row = Record<string, unknown>
export type Sample = {
  fields: string[]
  rows: Row[]
  limited: boolean
  note?: string
}

const rowLimit = 100

// Profiles describe the same rows the user can see. They never coerce a
// source value or send an inferred type or delimiter back to the converter.
export function readSample(preview: Preview, separator?: string): Sample {
  const empty = {fields: [], rows: [], limited: preview.truncated}
  if (preview.kind === 'csv' || preview.kind === 'tsv') {
    const table = Papa.parse<string[]>(preview.text, {
      delimiter: separator || (preview.kind === 'tsv' ? '\t' : ''),
      preview: rowLimit + 2, skipEmptyLines: true,
    })
    const [fields, ...records] = table.data
    if (!fields) return empty
    if (new Set(fields).size !== fields.length || fields.includes('')) {
      return {...empty, note: 'Missing or repeated column names. Check the header in the source file.'}
    }
    const partial = preview.truncated && !table.meta.truncated &&
      (!preview.text.endsWith('\n') || table.errors.some(error => error.code === 'MissingQuotes'))
    if (partial && !records.length) return {...empty, note: 'The header exceeds the preview limit.'}
    if (partial) records.pop()
    const rows = records.slice(0, rowLimit).map(values => Object.fromEntries(values.slice(0, fields.length).map((value, i) => [fields[i], value])))
    const inconsistent = records.some(values => values.length !== fields.length)
    const suspect = fields.length === 1 && /[,;\t|]/.test(fields[0])
    const note = suspect ? 'Only one column detected. Check the column separator in Advanced options.'
      : inconsistent ? 'Some preview rows differ in width from the header. Check the column separator and source file.' : undefined
    return {fields, rows, limited: preview.truncated || records.length > rowLimit, note}
  }

  let data = preview.data
  if (data === undefined && !preview.truncated) {
    try { data = JSON.parse(preview.text) } catch { return empty }
  }
  const values = Array.isArray(data) ? data : [data]
  const rows = values.slice(0, rowLimit).filter((value): value is Row => value !== null && typeof value === 'object' && !Array.isArray(value))
  return {fields: [...new Set(rows.flatMap(row => Object.keys(row)))], rows, limited: preview.truncated || values.length > rowLimit}
}

function shape(value: unknown) {
  if (typeof value === 'boolean') return 'Boolean'
  if (typeof value === 'number') return Number.isInteger(value) ? 'Integer' : 'Number'
  if (Array.isArray(value)) return 'Array'
  if (typeof value === 'object') return 'Object'
  const text = String(value)
  if (/^-?(0|[1-9]\d*)$/.test(text)) return 'Integer'
  if (/^-?(0|[1-9]\d*)(\.\d+)?([Ee][+-]?\d+)?$/.test(text)) return 'Number'
  if (/^\d{4}-\d\d-\d\d$/.test(text)) return 'Date-like'
  return 'Text'
}

export function profileField(rows: Row[], field: string) {
  const counts = new Map<string | boolean | number, number>()
  const types = new Set<string>()
  let missing = 0
  let nested = false
  for (const row of rows) {
    const value = Object.hasOwn(row, field) ? row[field] : null
    if (value === undefined || value === null || value === '') { missing++; continue }
    types.add(shape(value))
    if (typeof value === 'string' || typeof value === 'number' || typeof value === 'boolean') {
      counts.set(value, (counts.get(value) || 0) + 1)
    } else nested = true
  }
  if (types.has('Number')) types.delete('Integer')
  const type = types.size > 1 ? 'Mixed' : [...types][0] || 'Empty'
  const values = Array.from(counts, ([value, count]) => ({value: String(value), count})).sort((a,b) => b.count - a.count)
  return {field, type, missing, distinct: nested ? undefined : counts.size, values}
}
