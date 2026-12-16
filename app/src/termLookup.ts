import { post } from './api'
import type { Term, TermSearchResult, TerminologyAuditRow } from './types'

export type LookupColumn = 'label' | 'id' | 'concept_id'
export type LookupMatch = { database: string; term: Term; index: number }
export type LookupResults = {
  rows: LookupMatch[]
  searched: string[]
  limited: string[]
  failed: string[]
}

export function auditLookup(row: TerminologyAuditRow) {
  const database = row.ontology?.toLowerCase() || 'all'
  const column: LookupColumn = row.lookup_column === 'id' ? 'id'
    : row.lookup_column === 'concept_id' && database === 'ohdsi' ? 'concept_id' : 'label'
  return { database, column, query: String(row.lookup_query ?? row.source_label ?? '') }
}

// Fan out only on explicit Search. Keep the per-database result limits and
// provenance: the same spelling (or even code) can describe different terms.
export async function lookupTerms(databases: string[], column: LookupColumn, query: string): Promise<LookupResults> {
  const responses = await Promise.allSettled(databases.map(database =>
    post<TermSearchResult>('/api/ontology/search', {database, column, query})))
  const result: LookupResults = {rows: [], searched: [], limited: [], failed: []}
  responses.forEach((response, index) => {
    const database = databases[index]
    if (response.status === 'rejected') {
      if (databases.length === 1) throw response.reason
      result.failed.push(database)
      return
    }
    result.searched.push(database)
    if (response.value.truncated) result.limited.push(database)
    // CDISC can contain identical rows even within one result set.
    response.value.rows.forEach((term, index) => result.rows.push({database, term, index}))
  })
  if (databases.length > 1 && column === 'label') {
    const text = query.toLowerCase()
    result.rows.sort((a, b) => {
      const first = a.term.label.toLowerCase()
      const second = b.term.label.toLowerCase()
      return Number(second === text) - Number(first === text) || first.localeCompare(second)
    })
  }
  return result
}
