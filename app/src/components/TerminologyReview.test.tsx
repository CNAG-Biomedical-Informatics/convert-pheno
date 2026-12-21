import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { it, expect, vi } from 'vitest'
import TerminologyReview from './TerminologyReview'
import type { Artifact, TerminologyAudit, TerminologyAuditRow } from '../types'

const audit: TerminologyAudit={totalDecisions:1,previewRows:1,previewLimitPerAction:100,truncated:false,reportArtifactId:'term-audit',settings:{},counts:{keep:1,review_similarity:0,resolve_or_accept_fallback:0,review_source_fallback:0},rows:[{row:1,source_field:'Disease',source_value:'Asthma',lookup_query:'Asthma',converted_term_label:'Asthma',converted_term_id:'NCIT:C28397',ontology:'ncit',review_action:'keep',decision_reason:'exact_match'}]}
const report: Artifact={id:'term-audit',filename:'term-audit.xlsx',kind:'xlsx',mediaType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',encoding:'base64',content:''}

function showEvidence(values: Partial<TerminologyAuditRow>) {
  const row = {...audit.rows[0], lookup_column:'label', match_source:'db', configured_search_mode:'fuzzy',
    effective_search_mode:'fuzzy', text_similarity_method:'cosine', min_text_similarity_score:0.8,
    levenshtein_weight:0.1, ...values}
  render(<TerminologyReview audit={{...audit,rows:[row],counts:{[row.review_action]:1}}}
    report={report} onDownload={vi.fn()} onHelp={vi.fn()}/>)
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
}

it('shows the length note beside the original source code without changing the match', () => {
  const note = 'Label over 50 characters: used source ID'
  const row = {...audit.rows[0],source_field:'measurement',source_value:'LOINC:2157-6',
    source_label:'Long source label '.repeat(3).trim(),source_value_note:note,ontology:'ohdsi',
    lookup_column:'id',lookup_query:'LOINC:2157-6',
    converted_term_label:'Creatine kinase',converted_term_id:'LOINC:2157-6',decision_reason:'identifier_standard'}
  render(<TerminologyReview audit={{...audit,rows:[row]}} report={report} onDownload={vi.fn()} onHelp={vi.fn()}/>)
  const source = screen.getByText(note).closest('td')!
  expect(within(source).getByText('LOINC:2157-6')).toBeVisible()
  expect(screen.getByText('Creatine kinase')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
  expect(within(screen.getByLabelText('Match details')).getByText(row.source_label)).toBeVisible()
})

it('distinguishes final OHDSI lookups from editable source rules', () => {
  const review = {original:'',changes:[],busy:false,apply:vi.fn(),remove:vi.fn(),rerun:vi.fn(),openMapping:vi.fn()}
  render(<TerminologyReview audit={{...audit,rows:[{...audit.rows[0],ontology:'ohdsi'}]}}
    review={review} report={report} onDownload={vi.fn()} onHelp={vi.fn()} onSearch={vi.fn()}/>)
  expect(screen.getByText(/This audit shows the OHDSI lookup/)).toHaveTextContent('Beacon v2')
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
  expect(screen.getByRole('button',{name:'Search ohdsi.db'})).toBeVisible()
  expect(screen.queryByText(/edit a value lookup/)).not.toBeInTheDocument()
  expect(screen.queryByRole('button',{name:'Search & edit mapping'})).not.toBeInTheDocument()
})

it('keeps unused run settings out of exact matches even when fuzzy search was enabled', () => {
  showEvidence({lookup_resolution:'exact', retrieval_path:'exact_lookup', best_candidate_score:1})
  const match = within(screen.getByLabelText('Match details'))
  for (const value of ['NCIT', 'Label', 'SQLite', 'Exact match']) expect(match.getByText(value)).toBeVisible()
  expect(screen.queryByText('Similarity scoring')).not.toBeInTheDocument()
  expect(screen.getByText('cosine')).not.toBeVisible()
  expect(screen.getByText('Levenshtein weight')).not.toBeVisible()
  fireEvent.click(screen.getByText('Technical details'))
  expect(screen.getByText('Run settings')).toBeVisible()
  expect(screen.getByText('cosine')).toBeVisible()
  expect(screen.getByText('exact_lookup')).toBeVisible()
})

it('shows mixed scoring without the fuzzy weight and preserves a zero score gap', () => {
  showEvidence({effective_search_mode:'mixed', configured_search_mode:'mixed', text_similarity_method:'dice',
    lookup_resolution:'similarity', retrieval_path:'all_tokens', review_action:'review_similarity',
    decision_reason:'similarity_accepted', best_candidate_score:0.9, score_margin:0})
  const scoring = within(screen.getByLabelText('Similarity scoring'))
  for (const value of ['Dice', '0.9000', '0.8', '0.0000']) expect(scoring.getByText(value)).toBeVisible()
  expect(scoring.queryByText('Levenshtein weight')).not.toBeInTheDocument()
})

it('shows the rejected fuzzy candidate and its scoring without inventing a runner-up', () => {
  showEvidence({decision_reason:'score_below_threshold', review_action:'resolve_or_accept_fallback',
    lookup_resolution:'fallback_na', retrieval_path:'one_token_relaxed', converted_term_label:'NA',
    converted_term_id:'NCIT:NA0000', best_candidate_label:'Asthma', best_candidate_id:'NCIT:C28397',
    best_candidate_score:0})
  const scoring = within(screen.getByLabelText('Similarity scoring'))
  expect(scoring.getByText('Best candidate (not assigned)')).toBeVisible()
  expect(scoring.getByText(/Asthma .*NCIT:C28397/)).toBeVisible()
  expect(scoring.getByText('0.0000')).toBeVisible()
  expect(scoring.getByText('Levenshtein weight')).toBeVisible()
  expect(scoring.getByText('0.1')).toBeVisible()
  expect(scoring.queryByText('Score gap')).not.toBeInTheDocument()
})

it('does not show scoring when a fuzzy lookup returned no candidates', () => {
  showEvidence({retrieval_path:'all_tokens', review_action:'resolve_or_accept_fallback',
    decision_reason:'no_candidate', lookup_resolution:'fallback_na', best_candidate_score:''})
  expect(screen.queryByText('Similarity scoring')).not.toBeInTheDocument()
})

it('does not claim a database lookup for a term supplied by the mapping file', () => {
  showEvidence({match_source:'mapping', decision_reason:'direct_mapping', lookup_resolution:'direct_term',
    effective_search_mode:'not_used', lookup_column:'', lookup_query:''})
  const match = within(screen.getByLabelText('Match details'))
  expect(match.getByText('Mapping file')).toBeVisible()
  expect(match.queryByText('Database')).not.toBeInTheDocument()
  expect(match.queryByText('Search by')).not.toBeInTheDocument()
  expect(screen.queryByText('Similarity scoring')).not.toBeInTheDocument()
})

it('keeps the assigned fallback distinct from suggestions and lets users inspect the proposed OMOP ID', () => {
  const onSearch = vi.fn()
  const review = {
    source_field:'procedure', source_value:'OPCS4:L46.3', lookup_query:'Ligation of visceral branch of abdominal aorta NEC',
    converted_term_label:'No matching standard concept', converted_term_id:'OHDSI:NA0000', ontology:'ohdsi',
    review_action:'review_mapping' as const, decision_reason:'inactive_exact_label',
    mapping_path:'SNOMED:554721000000105 (OHDSI:3532277, inactive); SNOMED:175537008 (OHDSI:4306900, inactive) -> Maps to: SNOMED:25381003',
    best_candidate_label:'Ligation of artery', best_candidate_id:'OHDSI:4101470',
  }
  const rows = [review, {...review,match_source:'cache'}, audit.rows[0]]
  render(<TerminologyReview audit={{...audit,rows,totalDecisions:3,previewRows:3,counts:{keep:1,review_mapping:2}}}
    report={report} onDownload={vi.fn()} onHelp={vi.fn()} onSearch={onSearch}/>)
  expect(screen.getByRole('button',{name:'Needs review 1'})).toHaveAttribute('aria-pressed','true')
  fireEvent.click(screen.getByRole('button',{name:'Review mapping 1 2 total'}))
  expect(screen.getByText('Exact label: inactive')).toBeVisible()
  expect(screen.getByText('OHDSI:NA0000 (OMOP concept ID 0)')).toBeVisible()
  expect(screen.queryByText(/Ligation of artery/)).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
  expect(screen.getByText('Mapping path: '+review.mapping_path)).toBeVisible()
  expect(screen.getByText('Suggested only: Ligation of artery (OHDSI:4101470)')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Inspect suggestion'}))
  expect(onSearch).toHaveBeenCalledWith({database:'ohdsi',column:'concept_id',query:'4101470'})
})

it('does not present a replacement when the matching label has no single target', () => {
  const row = {...audit.rows[0],source_value:'kg',review_action:'review_mapping' as const,
    decision_reason:'non_standard_exact_label',mapping_path:'Test:1; Test:2'}
  render(<TerminologyReview audit={{...audit,rows:[row],counts:{review_mapping:1}}}
    report={report} onDownload={vi.fn()} onHelp={vi.fn()} onSearch={vi.fn()}/>)
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
  expect(screen.getByText('No single standard replacement found.')).toBeVisible()
  expect(screen.queryByRole('button',{name:'Inspect suggestion'})).not.toBeInTheDocument()
})

it('shows preserved source values separately from failed lookups and needs review', () => {
  const preserved = {...audit.rows[0], source_field:'geographicOrigin', source_value:'England', converted_term_label:'England', converted_term_id:'', lookup_query:'', match_source:'source', review_action:'preserve_source' as const, decision_reason:'source_value_preserved'}
  const unresolved = {...audit.rows[0], review_action:'resolve_or_accept_fallback' as const, decision_reason:'no_standard_concept'}
  render(<TerminologyReview audit={{...audit,totalDecisions:2,previewRows:2,counts:{...audit.counts,keep:0,preserve_source:1,resolve_or_accept_fallback:1},rows:[preserved,unresolved]}} report={report} onDownload={vi.fn()} onHelp={vi.fn()}/>)
  expect(screen.getByRole('button', {name:'Needs review 1'})).toHaveAttribute('aria-pressed','true')
  expect(within(screen.getByRole('table')).queryByText('England')).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', {name:/^Preserved/}))
  expect(within(screen.getByRole('table')).getAllByText('England')).toHaveLength(2)
  expect(within(screen.getByRole('table')).getByText('Preserved')).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
  const match = within(screen.getByLabelText('Match details'))
  expect(match.getByText('Input data')).toBeVisible()
  expect(match.getByText('Source value kept')).toBeVisible()
  expect(match.queryByText('Database')).not.toBeInTheDocument()
})
it('groups repeated terms by default but retains separate contexts and individual occurrences', () => {
  const repeated: TerminologyAudit = { ...audit, totalDecisions: 4, previewRows: 4, counts: {...audit.counts, keep: 4}, rows: [
    audit.rows[0], {...audit.rows[0], row: 2, source_record: 'person-2'},
    {...audit.rows[0], row: 3, ontology: 'other'},
    {...audit.rows[0], row: 4, source_field: 'History'},
  ] }
  render(<TerminologyReview audit={repeated} report={report} onDownload={vi.fn()} onHelp={vi.fn()}/>)
  expect(screen.getByLabelText('Display')).toHaveValue('unique')
  const table = screen.getByRole('table')
  expect(within(table).getAllByRole('row')).toHaveLength(4)
  expect(within(table).getByRole('cell', {name: '2'})).toBeInTheDocument()
  fireEvent.click(screen.getAllByRole('button', {name: 'Evidence'})[0])
  expect(screen.getByText(/Row 2 .*record person-2/)).not.toBeVisible()
  fireEvent.click(screen.getByText('Occurrences in preview (2)'))
  expect(screen.getByText(/Row 2 .*record person-2/)).toBeVisible()
  fireEvent.change(screen.getByLabelText('Display'), {target: {value: 'all'}})
  expect(within(table).getAllByRole('row')).toHaveLength(5)
  expect(screen.queryByText(/Occurrences in preview/)).not.toBeInTheDocument()
})
it('does not present preview group counts as complete totals', () => {
  render(<TerminologyReview audit={{...audit, truncated: true, totalDecisions: 1000, counts: {...audit.counts, keep: 1000}}} report={report} onDownload={vi.fn()} onHelp={vi.fn()}/>)
  expect(screen.getByText('Preview: 1 of 1,000 decisions. Excel includes all decisions.')).toBeVisible()
  expect(screen.getByRole('button',{name:'Keep 1 1,000 total'})).toBeVisible()
  expect(screen.getByRole('columnheader', {name: 'Occurrences in preview'})).toBeInTheDocument()
})
it('groups cached repetitions but keeps different source values and queries separate', () => {
  const row = {...audit.rows[0],source_field:'nancy_index_acute',source_value:'2',source_label:'2 - mild',lookup_query:'nancy_index_acute',match_source:'fallback_na'}
  const rows = [row, {...row,row:2,match_source:'cache'}, {...row,row:3,source_value:'3',source_label:'3 - moderate'}, {...row,row:4,lookup_query:''}]
  render(<TerminologyReview audit={{...audit,rows,previewRows:4,totalDecisions:4}} report={report} onDownload={vi.fn()} onHelp={vi.fn()}/>)
  expect(screen.getAllByRole('button',{name:'Evidence'})).toHaveLength(3)
  fireEvent.click(screen.getAllByRole('button',{name:'Evidence'})[0])
  expect(screen.getByText(/Row 2 .*cache/)).toBeInTheDocument()
  expect(screen.getByText(/Row 1 .*fallback_na/)).toBeInTheDocument()
  expect(screen.getByText('Fallback × 1 · Cache × 1')).toBeVisible()
})
it('shows one unresolved lookup across different individuals and raw values', () => {
  const row = {...audit.rows[0],review_action:'resolve_or_accept_fallback' as const,source_field:'nancy_index_acute',source_value:'2',source_label:'mild',lookup_query:'nancy_index_acute',converted_term_id:'NCIT:NA0000',converted_term_label:'NA',decision_reason:'no_candidate'}
  const rows = [row,{...row,row:2,source_value:'3',source_label:'moderate',match_source:'cache'}]
  render(<TerminologyReview audit={{...audit,rows,previewRows:2,totalDecisions:2,counts:{...audit.counts,keep:0,resolve_or_accept_fallback:2}}} report={report} onDownload={vi.fn()} onHelp={vi.fn()}/>)
  expect(screen.getAllByRole('button',{name:'Evidence'})).toHaveLength(1)
  expect(screen.getByRole('cell',{name:/2, 3/})).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
  expect(screen.getByText(/Row 2 .*moderate/)).toBeInTheDocument()
})
it('downloads the complete Excel report without reconstructing it from preview rows', () => {
  const onDownload = vi.fn()
  render(<TerminologyReview audit={audit} report={report} onDownload={onDownload} onHelp={vi.fn()}/>)
  fireEvent.click(screen.getByRole('button',{name:'Save Excel report...'}))
  expect(onDownload).toHaveBeenCalledWith(report)
})
it('keeps filters and expanded evidence during run polling and downloads the full audit', async () => {
  const onDownload=vi.fn(), onHelp=vi.fn()
  const {rerender}=render(<TerminologyReview audit={audit} report={report} onDownload={onDownload} onHelp={onHelp}/>)
  fireEvent.change(screen.getByLabelText('Search decisions'),{target:{value:'Asthma'}})
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
  rerender(<TerminologyReview audit={structuredClone(audit)} report={report} onDownload={onDownload} onHelp={onHelp}/>)
  await waitFor(() => expect(screen.getByLabelText('Search decisions')).toHaveValue('Asthma'))
  expect(screen.getByRole('button',{name:'Close'})).toHaveAttribute('aria-expanded','true')
  fireEvent.click(screen.getByRole('button',{name:'Save Excel report...'}))
  expect(onDownload).toHaveBeenCalledWith(report)
  fireEvent.click(screen.getByRole('button',{name:/How to review/}))
  expect(onHelp).toHaveBeenCalledOnce()
})
