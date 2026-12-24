export type OptionDefinition = {
  name: string
  label: string
  description?: string
  visibleWhen?: Record<string, string[]>
  kind: 'boolean' | 'integer' | 'number' | 'select' | 'string' | 'multiselect'
  values?: string[]
  default?: string | number | boolean | string[]
  minimum?: number
  maximum?: number
}

export type FileDefinition = {
  name: string
  label: string
  description?: string
  required: boolean
  multiple: boolean
  maximum?: number
  accept?: string[]
}

export type Conversion = {
  id: string
  label: string
  maturity?: string
  available: boolean
  streaming?: boolean
  omopConceptFields?: string[]
  unavailableReason?: string
  source: { id: string; label: string; kind: string; inputShape: string }
  target: { id: string; label: string; kind: string; defaultVersion?: string }
  entities: { default: string[]; supported: string[] }
  options: OptionDefinition[]
  resources: string[]
  input: { transports: Array<'json' | 'multipart'>; files: FileDefinition[] }
}

export type FileHandle = { id: string; filename: string; directory: boolean; bytes: number; displayPath?: string }
export type Draft = { conversion: string; options: Record<string, unknown>; output: { entities?: string[] } }
export type OutputFile = Omit<Artifact, 'content' | 'encoding'> & { bytes: number }
export type Job = {
  id: string; conversion: string; created: number; finished?: number; reviewOf?: string
  status: 'queued' | 'running' | 'cancelling' | 'completed' | 'failed' | 'cancelled' | 'interrupted'
  sources: string[]; options: Record<string, unknown>; output: Record<string, unknown>
  message?: string; directory?: string; outputDirectory?: string; engineVersion?: string; queuePosition?: number
  fingerprints?: Array<{ filename: string; role: string; sha256: string }>
  result?: { artifacts: OutputFile[]; warnings: string[]; meta: ResultMetadata }
}
export type Preview = { text: string; data?: unknown; truncated: boolean; kind?: string; previewNote?: string }
export type Resource = { id: string; installed: boolean; bundled: boolean; contentVersion: string; byteSize?: number; source?: string }
export type ConceptLookup = { state: 'found' | 'not_found' | 'not_assigned' | 'unavailable'; message?: string; database?: string; concept?: Record<string, string | number | null> }
export type Term = {
  id: string; label: string; curie?: string; concept_id?: number; vocabulary_id?: string; domain_id?: string
  standard_concept?: string; invalid_reason?: string
}
export type TermSearchResult = { database: string; rows: Term[]; truncated: boolean }
export type MappingTestResult = {
  inputRows: number; individuals: Record<string,unknown>[]; truncated: boolean
  audit?: TerminologyAudit; warnings: string[]
  rowPreviews?: {
    row: number; individualIndex?: number; truncated: boolean
    checks: (MappingCheck & {example?: ReportExample})[]; omissions: RecordCount[]
  }[]
}

export type Artifact = {
  id: string
  filename: string
  mediaType: string
  kind: 'json' | 'jsonld' | 'csv' | 'tsv' | 'xlsx'
  encoding: 'utf-8' | 'base64'
  content: string
}

export type ReviewAction =
  | 'keep'
  | 'review_mapping'
  | 'review_similarity'
  | 'resolve_or_accept_fallback'
  | 'review_source_fallback'
  | 'preserve_source'

export type TerminologyAuditRow = {
  row?: number | string
  source_record?: string
  source_field?: string
  source_value?: string
  source_label?: string
  source_value_note?: string
  lookup_query?: string
  converted_term_label?: string
  converted_term_id?: string
  ontology?: string
  review_action: ReviewAction
  decision_reason?: string
  mapping_path?: string
  best_candidate_label?: string
  best_candidate_id?: string
  best_candidate_score?: number | string
  score_margin?: number | string
  [key: string]: string | number | null | undefined
}

export type TerminologyAudit = {
  totalDecisions: number
  counts: Partial<Record<ReviewAction, number>>
  rows: TerminologyAuditRow[]
  previewRows: number
  previewLimitPerAction: number
  truncated: boolean
  reportArtifactId: string
  settings: {
    configuredSearchMode?: string
    textSimilarityMethod?: string
    minTextSimilarityScore?: number
    levenshteinWeight?: number
  }
}

export type RecordCount = {
  source: string; target: string; input: number; written: number
  excluded: number; skipped: number; note?: string
}
export type MappingCheck = {
  kind: 'field' | 'terminology' | 'relationship'
  source: string; target: string; status: string; reason: string; count: number
}
export type BeaconInput =
  | { inputVersion: string; inputVersionSource: 'selected' | 'metadata' | 'measures' | 'measurements' }
  | { inputVersionSource: 'mixed' | 'undetermined' }
export type ReportStage = {
  beacon?: BeaconInput | { outputVersion: string }
  omop?: { inputVersion?: string; declaredInputVersion?: string; outputVersion?: string }
  truncated?: Record<string, number>
  stage: string
  resolution?: { attempted: number; resolved: number }
  records: RecordCount[]
  checks: MappingCheck[]
  counts: Partial<Record<MappingCheck['kind'], Record<string, number>>>
}
export type ConversionReport = { schemaVersion: 1; conversion: string; stages: ReportStage[] }
// Indexed by stage and the original (unsorted) check position, not display order.
export type ReportDetail = { decisions?: number[]; conceptId?: number }
export type ReportDetails = Record<string, Record<number, ReportDetail>>
export type ReportExample = { input: string | null; output: string | null; inputNote?: string; outputNote?: string }
export type ReportExamples = Record<string, Record<number, ReportExample>>
export type ReviewScope = { check: MappingCheck; decisions: number[] }
type ResultMetadata = {
  beaconInput?: BeaconInput
  outputVersion?: string
  terminologyAudit?: TerminologyAudit
  conversionReport?: ConversionReport
  reportDetails?: ReportDetails
  hasReportExamples?: boolean
  reportExamples?: ReportExamples
}

export type ApiError = { ok: false; error: { code: string; message: string } }
export type ConversionResponse = {
  ok: true
  artifacts: Artifact[]
  warnings: string[]
  meta: ResultMetadata & { conversion: string }
}
