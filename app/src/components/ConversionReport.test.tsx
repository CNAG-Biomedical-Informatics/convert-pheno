import { fireEvent, render, screen, within } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import type { BeaconInput, ReportStage } from '../types'
import ConversionReport from './ConversionReport'

it.each<[BeaconInput, string]>([
  [{inputVersion: '2.0.0', inputVersionSource: 'measures'}, 'Beacon 2.0.0 (inferred from measures)'],
  [{inputVersion: '2.3.0', inputVersionSource: 'measurements'}, 'Beacon 2.3.0 (inferred from measurements)'],
  [{inputVersion: '2.0.0', inputVersionSource: 'selected'}, 'Beacon 2.0.0 (user-specified)'],
  [{inputVersion: '2.3.0', inputVersionSource: 'metadata'}, 'Beacon 2.3.0 (declared in metadata)'],
  [{inputVersionSource: 'undetermined'}, 'Beacon v2 (version unspecified)'],
  [{inputVersionSource: 'mixed'}, 'Beacon v2 (mixed layouts)'],
])('explains the Beacon input without raising an alert: %j', (beacon, label) => {
  const stage: ReportStage = {stage: 'bff2pxf', records: [], counts: {}, checks: [], beacon}
  render(<ConversionReport report={{schemaVersion: 1, conversion: stage.stage, stages: [stage]}} />)
  expect(screen.getByText('Input: ' + label)).toBeInTheDocument()
  expect(screen.queryByRole('alert')).not.toBeInTheDocument()
})

it('distinguishes the declared OMOP version from the reader layout', () => {
  const stage: ReportStage = {stage: 'omop2bff', records: [], counts: {}, checks: [],
    omop: {inputVersion: '5.4', declaredInputVersion: '5.3.1'}, beacon:{outputVersion:'2.0.0'}}
  render(<ConversionReport report={{schemaVersion: 1, conversion: stage.stage, stages: [stage]}} />)
  expect(screen.getByText('OMOP input: 5.3.1 (read as 5.4)')).toBeInTheDocument()
  expect(screen.getByText('Beacon output: 2.0.0')).toBeInTheDocument()
})

function showTerms(stage: ReportStage) {
  const review = vi.fn()
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}} onReview={review}/>)
  fireEvent.click(screen.getByRole('button',{name:'Terminology'}))
  return review
}

const assignment = {kind:'terminology' as const, source:'Diagnosis', target:'diseases.diseaseCode',
  status:'assigned', reason:'direct_mapping', count:3}

it('distinguishes an OMOP source ID substitution from a blank source value', () => {
  const field = {kind:'field' as const,source:'measures.assayCode',target:'MEASUREMENT.measurement_source_value'}
  const report: ReportStage = {stage:'bff2omop',records:[],counts:{field:{source_id_used:2}},checks:[
    {...field,status:'source_id_used',reason:'Label over 50 characters: used source ID',count:2},
  ]}
  const {rerender} = render(<ConversionReport report={{schemaVersion:1,conversion:report.stage,stages:[report]}}/>)
  const fields = screen.getByRole('button',{name:'Fields'})
  expect(fields).toHaveAccessibleDescription(/Info.*2 source IDs used/)
  const withBlank: ReportStage = {...report,counts:{field:{source_id_used:2,left_blank:1}},checks:[
    ...report.checks, {...field,status:'left_blank',reason:'Over 50 characters: no usable source ID, left blank',count:1},
  ]}
  rerender(<ConversionReport report={{schemaVersion:1,conversion:report.stage,stages:[withBlank]}}/>)
  expect(fields).toHaveAccessibleDescription(/Review.*1 left blank.*Check blank source fields/)
  fireEvent.click(fields)
  fireEvent.click(screen.getByRole('button',{name:/Used source ID 2/}))
  expect(screen.getByText('Label over 50 characters: used source ID')).toBeVisible()
  expect(screen.queryByText(/no usable source ID/)).not.toBeInTheDocument()
})

it('marks a partial conversion even when viewing the downstream step', () => {
  const stage = {stage:'omop2bff', records:[], counts:{}, checks:[], truncated:{MEASUREMENT:500}}
  const pxf = {stage:'bff2pxf', records:[], counts:{}, checks:[]}
  render(<ConversionReport report={{schemaVersion:1,conversion:'omop2pxf',stages:[stage,pxf]}}/>)
  expect(screen.getByText(/Partial results/)).toHaveTextContent('MEASUREMENT (500)')
})

it('links the terminology audit to the step that produced it', () => {
  const csv = {stage:'csv2bff', records:[], counts:{terminology:{assigned:3}}, checks:[assignment]}
  const pxf = {stage:'bff2pxf', records:[], counts:{}, checks:[]}
  const review = vi.fn()
  render(<ConversionReport report={{schemaVersion:1,conversion:'csv2pxf',stages:[csv,pxf]}} onReview={review}/>)
  fireEvent.click(screen.getByRole('button',{name:'Terminology'}))
  fireEvent.click(screen.getByRole('button',{name:'Review terms'}))
  expect(review).toHaveBeenCalledOnce()
})

it('shows both steps without a table and keeps each row tied to the correct step', () => {
  const first: ReportStage = {stage:'csv2bff', records:[], counts:{terminology:{unresolved:2}},
    resolution:{attempted:2,resolved:0}, checks:[{...assignment,status:'unresolved',count:2}]}
  const last: ReportStage = {stage:'bff2omop', records:[], counts:{terminology:{resolved:3}},
    resolution:{attempted:3,resolved:3}, checks:[{...assignment,status:'resolved'}]}
  render(<ConversionReport report={{schemaVersion:1,conversion:'csv2omop',stages:[first,last]}} onReview={vi.fn()}/>)
  expect(screen.queryByRole('table')).not.toBeInTheDocument()
  expect(screen.getByText('0 of 2 lookups matched')).toBeVisible()
  expect(screen.getByText('3 of 3 lookups matched')).toBeVisible()
  const [before, after] = screen.getAllByRole('button',{name:'Terminology'})
  fireEvent.click(before)
  expect(screen.queryByRole('button',{name:'Review terms'})).not.toBeInTheDocument()
  fireEvent.click(after)
  expect(screen.getByRole('button',{name:'Review terms'})).toBeVisible()
})

it('opens only the selected step and resets its filters to the flagged occurrences', () => {
  const first: ReportStage = {stage:'csv2bff', records:[], counts:{terminology:{unresolved:2}},
    resolution:{attempted:2,resolved:0}, checks:[{...assignment,status:'unresolved',count:2}]}
  const last: ReportStage = {stage:'bff2omop', records:[], counts:{terminology:{resolved:4,ineligible:2}},
    resolution:{attempted:6,resolved:4}, checks:[
      {...assignment, status:'resolved', reason:'domain_exact', source:'Exact', count:3},
      {...assignment, status:'resolved', reason:'domain_label_similarity', source:'Suggested', count:1},
      {...assignment, status:'ineligible', reason:'inactive_concept', source:'Inactive', count:2},
    ]}
  render(<ConversionReport report={{schemaVersion:1,conversion:'csv2omop',stages:[first,last]}}/>)
  const shortcuts = within(screen.getByRole('group',{name:'Review first'}))
  expect(shortcuts.getByRole('button',{name:'Step 1: 2 unmatched lookups'})).toBeVisible()
  const jump = shortcuts.getByRole('button',{name:'Step 2: 3 term occurrences'})
  fireEvent.click(jump)
  const [before, after] = screen.getAllByRole('button',{name:'Terminology'})
  expect(before).toHaveAttribute('aria-expanded','false')
  expect(after).toHaveFocus()
  expect(screen.getByRole('button',{name:'For review 3'})).toHaveAttribute('aria-pressed','true')
  const table = () => within(screen.getByRole('table',{name:'Terminology checked'}))
  expect(table().getByText('Suggested')).toBeVisible()
  expect(table().getByText('Inactive')).toBeVisible()
  expect(table().queryByText('Exact')).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button',{name:'All 6'}))
  expect(table().getByText('Exact')).toBeVisible()
  fireEvent.click(jump)
  expect(table().queryByText('Exact')).not.toBeInTheDocument()
})

it('keeps skipped entries separate from exclusions and grouped records', () => {
  const stage: ReportStage = {stage:'openehr2bff', counts:{}, checks:[], records:[
    {source:'COMPOSITION',target:'individuals',input:4,written:1,skipped:0,excluded:0},
    {source:'A',target:'measures',input:3,written:2,skipped:1,excluded:0,note:'No value'},
    {source:'B',target:'treatments',input:2,written:0,skipped:0,excluded:2,note:'Excluded by condition'},
  ]}
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}}/>)
  expect(screen.getByText(/4 compositions/)).toHaveTextContent('1 individual')
  const records = screen.getByRole('button',{name:'Records'})
  expect(records).toHaveAccessibleDescription('Review 1 skipped · 2 excluded by mapping rules Check skipped entries')
  fireEvent.click(screen.getByRole('button',{name:'1 skipped entry'}))
  expect(records).toHaveFocus()
  const filters = within(screen.getByRole('group',{name:'Filter records'}))
  expect(filters.getByRole('button',{name:'Skipped entries'})).toHaveAttribute('aria-pressed','true')
  expect(filters.getByRole('button',{name:'Skipped entries'})).toHaveAccessibleDescription(/could not write the entry/)
  expect(filters.getByRole('button',{name:'Excluded by rule'})).toHaveAccessibleDescription(/left the entry out on purpose/)
  const table = () => within(screen.getByRole('table',{name:'Record counts'}))
  expect(table().getByRole('button',{name:'Skipped'})).toHaveAttribute('title',expect.stringContaining('missing value'))
  expect(table().getByRole('button',{name:'Excluded'})).toHaveAttribute('title',expect.stringContaining('on purpose'))
  expect(table().getByText('No value')).toBeVisible()
  expect(table().queryByText('Excluded by condition')).not.toBeInTheDocument()
  fireEvent.click(filters.getByRole('button',{name:'Excluded by rule'}))
  expect(table().getByText('Excluded by condition')).toBeVisible()
  expect(table().queryByText('No value')).not.toBeInTheDocument()
  fireEvent.click(filters.getByRole('button',{name:'All'}))
  expect(table().getByText('COMPOSITION')).toBeVisible()
  fireEvent.click(records)
  expect(screen.queryByRole('table')).not.toBeInTheDocument()
})

it('counts study events, not people, and explains missing optional values', () => {
  const stage: ReportStage = {stage:'cdiscodm2bff',counts:{},checks:[],records:[
    {source:'ODM study events',target:'individuals',input:36,written:36,skipped:0,excluded:0},
    {source:'calprotectin',target:'measures',input:36,written:3,skipped:33,excluded:0,note:'No source value'},
  ]}
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}}/>)
  expect(screen.getByText(/36 ODM study events/)).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Records'}))
  expect(screen.getByText('Source field empty or missing')).toHaveAttribute('title',expect.stringContaining('calprotectin'))
})

it('explains record relationships without presenting them as web links', () => {
  const stage: ReportStage = {stage:'omop2bff', records:[], counts:{relationship:{linked:12,missing:1}},
    checks:[{kind:'relationship',source:'MEASUREMENT.visit_occurrence_id',target:'measures._visit.occurrence_id',
      status:'missing',reason:'Visit not in the supplied visit table',count:1}]}
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}}/>)
  const relationships = screen.getByRole('button',{name:'Visit information'})
  expect(relationships).toHaveAccessibleDescription('Info 1 event without visit context')
  fireEvent.click(relationships)
  expect(screen.getByText('Visit not in the supplied visit table')).toBeVisible()
})

it('distinguishes missing people and defaults from values kept in source fields', () => {
  const stage: ReportStage = {stage:'omop2bff', records:[], counts:{relationship:{missing:1}, field:{source_only:2}},
    checks:[{kind:'relationship',source:'DRUG_EXPOSURE.person_id',target:'individuals.id',
      status:'missing',reason:'Missing or empty person ID',count:1}]}
  const next: ReportStage = {stage:'bff2pxf', records:[], counts:{field:{defaulted:2,preserved:1}}, checks:[
    {kind:'field',source:'sample',target:'id',status:'preserved',reason:'Copied',count:1},
    {kind:'field',source:'date',target:'timestamp',status:'defaulted',reason:'Missing date',count:2},
  ]}
  render(<ConversionReport report={{schemaVersion:1,conversion:'omop2pxf',stages:[stage,next]}}/>)
  expect(screen.getByRole('button',{name:'Person IDs'})).toHaveAccessibleDescription('Review 1 missing Check IDs against PERSON')
  const [kept, defaults] = screen.getAllByRole('button',{name:'Fields'})
  expect(kept).toHaveAccessibleDescription('Info 2 kept in source fields only')
  expect(defaults).toHaveAccessibleDescription('Review 2 defaulted Check default values')
  expect(screen.getByRole('button',{name:'Step 1: 1 missing ID'})).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Step 2: 2 defaulted values'}))
  expect(screen.getByRole('button',{name:'Defaulted 2'})).toHaveAttribute('aria-pressed','true')
  expect(screen.queryByRole('button',{name:'For review 2'})).not.toBeInTheDocument()
  expect(screen.queryByText('Copied')).not.toBeInTheDocument()
})

it('reports only omitted visit links for Phenopackets, not invented person checks', () => {
  const stage: ReportStage = {stage:'bff2pxf', records:[], counts:{relationship:{unmapped:3}},
    checks:[{kind:'relationship',source:'measures._visit',target:'measurements',
      status:'unmapped',reason:'Encounter link not carried into Phenopackets',count:3}]}
  const {rerender} = render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}}/>)
  const visits = screen.getByRole('button',{name:'Visit information'})
  expect(visits).toHaveAccessibleDescription('Info 3 visit links not retained in Phenopackets')
  expect(screen.queryByRole('group',{name:'Review first'})).not.toBeInTheDocument()
  fireEvent.click(visits)
  expect(screen.getByText(/not distinct visits/)).toBeVisible()
  rerender(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[{...stage,checks:[],counts:{}}]}}/>)
  expect(screen.queryByRole('button',{name:'Visit information'})).not.toBeInTheDocument()
})

it('keeps visit checks separate from person ID matches on the same events', () => {
  const stage: ReportStage = {stage:'bff2omop',records:[],counts:{relationship:{linked:3,preserved:2}},checks:[
    {kind:'relationship',source:'PERSON.person_id',target:'MEASUREMENT.person_id',status:'linked',reason:'Mapped person',count:3},
    {kind:'relationship',source:'measures._visit.occurrence_id',target:'MEASUREMENT.visit_occurrence_id',status:'preserved',reason:'Visit ID copied',count:2},
  ]}
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}}/>)
  expect(screen.getByRole('button',{name:'People and visits'})).toHaveAccessibleDescription('Info 3 events have the expected person ID · 2 visit IDs checked')
})

it('shows which source terms failed and scopes the audit to just the selected term', () => {
  const review = vi.fn()
  const failure = {...assignment, source:'ethnicity',target:'PERSON.race_concept_id',
    status:'unresolved',reason:'no_standard_concept',count:3}
  const stage: ReportStage = {stage:'bff2omop',records:[],counts:{terminology:{unresolved:3,resolved:1}},
    resolution:{attempted:4,resolved:1},checks:[
      {...assignment,source:'sex',status:'resolved',reason:'identifier_standard',count:1},failure,
    ]}
  const term = {source_value:'NCIT:C41261',source_label:'British',review_action:'resolve_or_accept_fallback' as const}
  const other = {...term,source_value:'NCIT:C41260',source_label:'Asian or Asian British'}
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}} onReview={review}
    decisions={[term, other, term]} details={{bff2omop:{1:{decisions:[2,0,1],conceptId:0}}}}/>)
  fireEvent.click(screen.getByRole('button',{name:'Terminology'}))
  const table = () => within(screen.getByRole('table',{name:'Terminology checked'}))
  const [,first,second,matched] = table().getAllByRole('row')
  expect(first).toHaveTextContent('British')
  expect(first).toHaveTextContent('NCIT:C41261')
  expect(within(first).getByRole('cell',{name:'2'})).toBeVisible()
  expect(second).toHaveTextContent('Asian or Asian British')
  expect(second).toHaveTextContent('NCIT:C41260')
  expect(matched).toHaveTextContent('Exact standard concept')
  fireEvent.click(within(first).getByRole('button'))
  expect(review).toHaveBeenLastCalledWith({check:{...failure,count:2},decisions:[2,0]})
  fireEvent.click(within(second).getByRole('button'))
  expect(review).toHaveBeenLastCalledWith({check:{...failure,count:1},decisions:[1]})
  fireEvent.click(screen.getByLabelText('Show source terms'))
  expect(table().getAllByRole('row')).toHaveLength(3)
  expect(screen.getByRole('table',{name:'Terminology checked'})).not.toHaveTextContent('British')
})

it('keeps direct assignments out of the vocabulary resolution rate', () => {
  const review = showTerms({
    stage:'csv2bff', records:[], counts:{terminology:{assigned:3,resolved:1,unresolved:1}},
    resolution:{attempted:2,resolved:1},
    checks:[assignment,
      {...assignment, source:'Sex (ncit.label)',status:'resolved',reason:'exact_match',count:1},
      {...assignment, source:'Finding (hpo.id)',status:'unresolved',reason:'no_candidate',count:1}],
  })
  expect(screen.getByRole('button',{name:'All 5'})).toBeVisible()
  expect(screen.getByText('1 of 2').parentElement).toHaveTextContent('50%')
  fireEvent.click(screen.getByRole('button',{name:'Assigned 3'}))
  expect(screen.getByText('Assigned without a lookup')).toBeVisible()
  expect(screen.queryByText('No matching term')).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button',{name:'Review terms'}))
  expect(review).toHaveBeenCalledOnce()
})

it('does not present a percentage for an assignment-only mapping', () => {
  showTerms({stage:'csv2bff', records:[], counts:{terminology:{assigned:3}}, checks:[assignment]})
  expect(screen.getByText('No vocabulary lookup in this step.')).toBeVisible()
  expect(screen.queryByText(/%/)).not.toBeInTheDocument()
  expect(screen.queryByRole('group',{name:'Review first'})).not.toBeInTheDocument()
})

it('distinguishes an embedded FHIR biosample from the person’s other events', () => {
  const stage: ReportStage = {stage:'fhir2bff', records:[
    {source:'Patient', target:'individuals', input:1, written:1, skipped:0, excluded:0},
    {source:'Observation', target:'measures', input:1, written:3, skipped:0, excluded:0},
  ], counts:{relationship:{linked:4}, terminology:{source_code:3}}, checks:[
    {kind:'relationship', source:'Observation patient ID', target:'individuals.id', status:'linked', reason:'Person IDs match', count:3},
    {kind:'relationship', source:'Specimen patient ID', target:'info.phenopacket.biosamples.individualId', status:'linked', reason:'Person IDs match', count:1},
    {...assignment, source:'Observation.code', target:'measures.assayCode', status:'source_code', reason:'Code supplied by the source; no lookup'},
  ]}
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}}/>)
  expect(screen.getByText(/1 Patient resource/)).toBeVisible()
  expect(screen.getByRole('button',{name:'Person IDs'})).toHaveAccessibleDescription('Info 3 events and 1 biosample have the expected person ID')
  expect(screen.getByRole('button',{name:'Terminology'})).toHaveAccessibleDescription('Info 3 source codes')
})

it.each([['i2b22bff','VISIT_DIMENSION'],['pcornet2bff','ENCOUNTER'],['sentinel2bff','ENCOUNTER']])(
  'points missing visits to the corresponding %s table', (name,table) => {
    const stage: ReportStage = {stage:name, records:[], counts:{relationship:{missing:1}}, checks:[
      {kind:'relationship', source:'Encounter ID', target:'measures._visit.occurrence_id', status:'missing', reason:'No matching visit', count:1},
    ]}
    render(<ConversionReport report={{schemaVersion:1,conversion:name,stages:[stage]}}/>)
    const visits = screen.getByRole('button',{name:'Visit information'})
    expect(visits).toHaveAccessibleDescription('Info 1 event without visit context')
    fireEvent.click(visits)
    expect(screen.getByText(/For visit details/)).toHaveTextContent('check the IDs in ' + table + '.')
  },
)

it('does not guess which term failed when an older report has no audit links', () => {
  const stage: ReportStage = {stage:'bff2omop',records:[],counts:{terminology:{unresolved:1}},
    resolution:{attempted:1,resolved:0},checks:[{...assignment,status:'unresolved',count:1,reason:'no_standard_concept'}]}
  render(<ConversionReport report={{schemaVersion:1,conversion:stage.stage,stages:[stage]}}
    onReview={vi.fn()} decisions={[{source_label:'Unrelated lookup',review_action:'keep'}]}/>)
  fireEvent.click(screen.getByRole('button',{name:'Terminology'}))
  expect(screen.getByText(/Some terms are not linked/)).toBeVisible()
  expect(screen.getByRole('button',{name:'Review terms'})).toBeVisible()
  expect(screen.queryByText('Unrelated lookup')).not.toBeInTheDocument()
})
