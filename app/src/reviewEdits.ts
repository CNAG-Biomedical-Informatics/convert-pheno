import { parseDocument } from 'yaml'
import { changeAlias, columnTracks, editValue, uniqueValueQuery, type Link, type Lookup } from './mappingColumns'
import { patchMapping } from './mappingEdits'
import { auditLookup } from './termLookup'
import type { TermSearchRequest } from './components/TermSearch'
import type { TerminologyAuditRow } from './types'

export type ReviewValue = string | {id: string; label: string}
export type ReviewRule = { field: string; key: string; query: Lookup }
export type ReviewChange = ReviewRule & { value: ReviewValue }

export function reviewColumn(text?: string, field?: string) {
  if (!text || !field) return []
  try { return columnTracks(text,[field])[0].links }
  catch { return [] } // An unsupported mapping still allows read-only search.
}

// Use the label seen by the engine (not a raw REDCap choice code). A group
// can represent more than one label, or more than one mapping can use a field.
// In either case a search is still useful, but cannot select a rule for us.
export function reviewRule(links: Link[], rows: TerminologyAuditRow[], target?:string): ReviewRule | undefined {
  const [row] = rows
  const field = row?.source_field
  const key = String(row?.source_label ?? '')
  if (!field || !key || !row.ontology || !row.lookup_query || row.ontology === 'ohdsi') return
  if (rows.some(other => other.source_field !== field || other.ontology !== row.ontology ||
    String(other.source_label ?? '') !== key || other.lookup_query !== row.lookup_query ||
    other.lookup_column !== row.lookup_column)) return
  const query = uniqueValueQuery(links,row.ontology,key,target)
  if (!query || query.column !== row.lookup_column) return
  for (const member of rows) {
    const raw = String(member.source_value ?? '')
    const expected = query.aliases[key] ?? (query.column === 'id' ? query.aliases[raw] ?? raw : key)
    if (expected !== member.lookup_query || query.reviewed.includes(raw)) return
  }
  return {field,key,query}
}

export function applyReviewChange(text: string, {query,key,value}: ReviewChange) {
  const target = query.path.slice(0,-1)
  const alias = typeof value === 'string'
  const doc = query.shared ? parseDocument(text) : undefined
  if (!doc || doc.hasIn(alias ? query.path : target)) {
    const local = {...query,shared:false}
    return alias ? changeAlias(text,local,key,value) : editValue(text,local,key,value)
  }
  const lookup = {from:'value', ...(query.column==='id' ? {column:'id'} : {}), aliases:{[key]:value}}
  if (doc.hasIn(target)) return patchMapping(text,[{path:query.path,value:lookup}])
  return patchMapping(text,[{path:target,value:alias ? {query:lookup} : {terms:{[key]:value}}}])
}

export function reviewSearch(row: TerminologyAuditRow, rule: ReviewRule, apply: (change:ReviewChange)=>void): TermSearchRequest {
  return {...auditLookup(row),edit:{
    description:rule.field+' = “'+rule.key+'”',
    target:rule.query.target,
    apply:value=>apply({...rule,value}),
    saveTerm:value=>apply({...rule,value}),
  }}
}
