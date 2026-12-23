import { FileInput, Search, TextCursorInput, Pin, Braces, Combine, BadgeCheck } from 'lucide-react'

// Shared by detailed connections, overview nodes and the legend.
const actions = {
  read: { label: 'Read a field', Icon: FileInput },
  search: { label: 'Database lookup', Icon: Search },
  query: { label: 'Use this search text', Icon: TextCursorInput },
  fixed: { label: 'Use a fixed value', Icon: Pin },
  reviewed: { label: 'Reviewed term', Icon: BadgeCheck },
  combine: { label: 'Combine columns', Icon: Combine },
  complex: { label: 'Inspect YAML rule', Icon: Braces },
}
export type MappingAction = keyof typeof actions
export function actionFor(kind: string): MappingAction {
  if (kind === 'Fixed search text') return 'query'
  if (kind === 'Fixed value') return 'fixed'
  if (kind === 'Reviewed term') return 'reviewed'
  if (kind === 'Multiple source fields') return 'combine'
  if (kind === 'Terminology search' || kind === 'Search with aliases') return 'search'
  if (kind === 'Complex mapping') return 'complex'
  return 'read'
}
export function ActionLabel({ action, compact = false, description }: { action: MappingAction; compact?: boolean; description?: string }) {
  const { Icon } = actions[action]
  const label = description || actions[action].label
  return <span className={`mapping-action-label mapping-action-${action}`} title={label} role={compact ? 'img' : undefined} aria-label={compact ? label : undefined}><Icon aria-hidden="true" />{!compact && label}</span>
}
