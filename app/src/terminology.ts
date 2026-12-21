import type { Job, ReviewAction, TerminologyAuditRow } from './types'

// Keep the report's original audit indexes. Filtering, grouping and sorting
// in Review change display positions, but not the decision objects.
export function auditDestinations(job: Job) {
  const targets = new Map<TerminologyAuditRow,string>()
  const meta = job.result?.meta
  for (const stage of meta?.conversionReport?.stages ?? []) {
    for (const [index,detail] of Object.entries(meta?.reportDetails?.[stage.stage] ?? {})) {
      const target = stage.checks[Number(index)]?.target
      if (!target) continue
      for (const i of detail.decisions ?? []) {
        const row = meta?.terminologyAudit?.rows[i]
        if (row) targets.set(row,target)
      }
    }
  }
  return targets
}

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

export function fieldLabel(field: string) {
  return field.replaceAll('_', ' ').replace(/^./, (character) => character.toUpperCase())
}

export function decisionReason(reason?: string) {
  switch (reason?.replace(/^mapped_/, '')) {
    case 'direct_mapping': return 'Assigned without a lookup'
    case 'source_value_preserved': return 'Source value kept'
    case 'source_value_omitted': return 'OMOP source field left blank'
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
    default: return fieldLabel(reason || 'not recorded')
  }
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
