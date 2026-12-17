import type { ReviewAction, TerminologyAuditRow } from './types'

export const ACTIONS: Array<{
  action: ReviewAction
  label: string
  shortLabel: string
  description: string
}> = [
  { action: 'keep', label: 'Keep', shortLabel: 'Keep', description: 'Exact, direct, or configured' },
  { action: 'preserve_source', label: 'Preserved', shortLabel: 'Preserved', description: 'Source text retained; no lookup needed' },
  { action: 'review_mapping', label: 'Review mapping', shortLabel: 'Review mapping', description: 'Exact label, but no active standard concept was assigned. See Evidence.' },
  { action: 'review_similarity', label: 'Review similarity', shortLabel: 'Review', description: 'Confirm lexical matches' },
  { action: 'resolve_or_accept_fallback', label: 'Unresolved', shortLabel: 'Unresolved', description: 'Map or accept fallback' },
  { action: 'review_source_fallback', label: 'Source fallback', shortLabel: 'Fallback', description: 'Inspect source-derived terms' },
]

export const ACTIONABLE = new Set<ReviewAction>([
  'review_mapping',
  'review_similarity',
  'resolve_or_accept_fallback',
  'review_source_fallback',
])

export function actionMetadata(action: ReviewAction) {
  return ACTIONS.find((item) => item.action === action) || ACTIONS[0]
}

export function decisionSource(row: TerminologyAuditRow) {
  switch (row.match_source) {
    case 'db': return 'SQLite'
    case 'cache': return 'Cache'
    case 'mapping': return 'Mapping file'
    case 'source': return 'Input data'
    case 'source_fallback': return 'Source fallback'
    case 'define_xml': return 'Define-XML'
    case 'cdisc_to_ncit': return 'CDISC to NCIT'
    case 'fallback_na': return 'Fallback'
    default: return row.match_source ? String(row.match_source).replaceAll('_',' ') : 'Not recorded'
  }
}
