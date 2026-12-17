import { beforeEach, expect, it, vi } from 'vitest'
import { fireEvent, render, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { getResources, post } from '../api'
import { auditLookup } from '../termLookup'
import { TerminologyPane } from './TermSearch'
import InspectorSearch from './InspectorSearch'

vi.mock('../api', () => ({ getResources: vi.fn(), post: vi.fn() }))

const available = ['ncit','hpo','ohdsi'].map(id=>({id, installed:true, bundled:true, contentVersion:'v0'}))
const url = '/api/ontology/search'
const match = {database:'ncit',rows:[{label:'Asthma',id:'C28397'}],truncated:false}

beforeEach(()=>{
  vi.resetAllMocks()
  vi.mocked(getResources).mockResolvedValue(available)
  vi.mocked(post).mockResolvedValue(match)
})

it('starts a new search with Exact code and keeps leading zeroes', async ()=>{
  const user = userEvent.setup()
  render(<TerminologyPane active onClose={vi.fn()}/>)
  await screen.findByText('hpo.db')
  const mode = screen.getByLabelText('Match by')
  expect(mode).toHaveValue('id')
  expect(within(mode).getAllByRole('option')[0]).toHaveTextContent('Exact code')
  await user.type(screen.getByRole('searchbox'),'0002099{Enter}')
  expect(post).toHaveBeenCalledWith(url,{database:'hpo',column:'id',query:'0002099'})
})

it('can store a reviewed pair or an ID alias without changing how the rule matches', async ()=>{
  const edit = {description:'Diagnosis = Ashtma', apply:vi.fn(), saveTerm:vi.fn()}
  vi.mocked(post).mockResolvedValue({...match,rows:[{...match.rows[0],curie:'NCIT:C28397'}]})
  const user = userEvent.setup()
  render(<TerminologyPane active request={{database:'ncit',column:'id',query:'Asthma',edit}} onClose={vi.fn()}/>)
  await user.selectOptions(screen.getByLabelText('Match by'),'label')
  await user.click(screen.getByRole('button',{name:'Search'}))
  await user.click(await screen.findByRole('button',{name:'Use ID'}))
  expect(edit.apply).not.toHaveBeenCalled()
  await user.click(screen.getByText('Apply to draft'))
  expect(edit.apply).toHaveBeenCalledWith('NCIT:C28397')
  await user.click(screen.getByRole('button',{name:'Save term'}))
  expect(edit.saveTerm).not.toHaveBeenCalled()
  await user.click(screen.getByText('Apply to draft'))
  expect(edit.saveTerm).toHaveBeenCalledWith({id:'NCIT:C28397',label:'Asthma'})
  expect(edit.apply).toHaveBeenCalledOnce()
})

it('preserves the query when switching modes and limits an OMOP ID to OHDSI', async ()=>{
  const user = userEvent.setup()
  const request = auditLookup({review_action:'keep',ontology:'ohdsi',lookup_column:'concept_id',lookup_query:'9201'})
  render(<TerminologyPane active request={request} onClose={vi.fn()}/>)
  const textbox = screen.getByRole('searchbox')
  expect(textbox).toHaveFocus()
  expect(textbox).toHaveValue('9201')
  await screen.findByRole('option',{name:'OMOP concept ID'})
  expect(screen.getByLabelText('Match by')).toHaveValue('concept_id')
  await user.keyboard('{Enter}')
  expect(post).toHaveBeenCalledWith(url,{database:'ohdsi',column:'concept_id',query:'9201'})
  await user.selectOptions(screen.getByLabelText('Match by'),'id')
  expect(textbox).toHaveValue('9201')
  expect(screen.queryByRole('table')).not.toBeInTheDocument()
  await user.click(screen.getByRole('button',{name:/Databases to search/}))
  await user.click(screen.getByRole('button',{name:'Only hpo.db'}))
  expect(screen.queryByRole('option',{name:'OMOP concept ID'})).not.toBeInTheDocument()
  expect(screen.getByLabelText('Match by')).toHaveValue('id')
  expect(textbox).toHaveValue('9201')
  expect(post).toHaveBeenCalledOnce()
})

it('searches only the checked databases, with exact labels before prefix results and no cross-database edits', async ()=>{
  vi.mocked(post).mockResolvedValueOnce({...match,rows:[{label:'Asthma attack',id:'C001'},...match.rows]})
    .mockResolvedValueOnce({database:'hpo',rows:[{label:'Asthma',id:'0002099'}],truncated:true})
  const request = {database:'ncit',query:'asthma',edit:{description:'Replace',apply:vi.fn()}}
  const user = userEvent.setup()
  render(<TerminologyPane active request={request} onClose={vi.fn()}/>)
  await user.click(screen.getByRole('button',{name:/Databases to search/}))
  await user.click(screen.getByRole('checkbox',{name:'hpo.db'}))
  await user.keyboard('{Escape}')
  expect(screen.queryByRole('checkbox',{name:'ncit.db'})).not.toBeInTheDocument()
  expect(post).not.toHaveBeenCalled()
  await user.click(screen.getByRole('button',{name:'Search'}))
  const rows = within(await screen.findByRole('table')).getAllByRole('row')
  expect(post).toHaveBeenCalledTimes(2)
  expect(post).toHaveBeenCalledWith(url,{database:'ncit',column:'label',query:'asthma'})
  expect(post).toHaveBeenCalledWith(url,{database:'hpo',column:'label',query:'asthma'})
  expect(rows[1]).toHaveTextContent('C28397')
  expect(rows[2]).toHaveTextContent('0002099')
  expect(rows[3]).toHaveTextContent('Asthma attack')
  expect(screen.getByText(/First 25 only: hpo.db/)).toBeVisible()
  expect(screen.queryByRole('button',{name:'Use label'})).not.toBeInTheDocument()
})

it('reports partial failures without hiding matches or querying a missing database', async ()=>{
  vi.mocked(getResources).mockResolvedValue([...available.slice(0,2),{...available[2],installed:false}])
  vi.mocked(post).mockResolvedValueOnce(match).mockRejectedValueOnce(new Error('Unavailable'))
  const user = userEvent.setup()
  render(<TerminologyPane active onClose={vi.fn()}/>)
  await screen.findByText('ncit.db')
  await user.selectOptions(screen.getByLabelText('Match by'),'label')
  await user.type(screen.getByRole('searchbox'),'asthma{Enter}')
  expect(await screen.findByRole('alert')).toHaveTextContent('Could not search hpo.db')
  expect(screen.getByText('C28397')).toBeVisible()
  expect(post).toHaveBeenCalledTimes(2)
  await user.click(screen.getByRole('button',{name:/Databases to search/}))
  expect(screen.getByRole('checkbox',{name:/ohdsi.db/})).toBeDisabled()
  await user.click(screen.getByRole('checkbox',{name:'All installed databases'}))
  expect(screen.getByRole('button',{name:'Search'})).toBeDisabled()
  expect(screen.getByText('Select at least one database.')).toBeVisible()
})

it('only pre-fills the selected label from nested values and does not search automatically', async ()=>{
  const search = vi.fn()
  render(<InspectorSearch onSearch={search} value={[{type:{id:'NCIT:C28397',label:'Asthma'}, notes:'Not a lookup'},
    {type:{id:'HP:0001250',label:'Seizure'}}]}/>)
  fireEvent.change(screen.getByLabelText('Term to inspect'),{target:{value:'Seizure'}})
  fireEvent.click(screen.getByRole('button',{name:'Search this label'}))
  expect(search).toHaveBeenCalledWith({database:'all', query:'Seizure'})
  expect(post).not.toHaveBeenCalled()
})

it('narrows loaded OHDSI matches locally by domain and status, keeping inactive concepts distinct', async ()=>{
  const user = userEvent.setup()
  vi.mocked(post).mockResolvedValueOnce({database:'ohdsi',truncated:false,rows:[
    {label:'Asthma',id:'195967001',concept_id:317009,domain_id:'Condition',vocabulary_id:'SNOMED',standard_concept:'S'},
    {label:'Asthma',id:'J45',concept_id:1569488,domain_id:'Condition',vocabulary_id:'ICD10CM'},
    {label:'Asthma',id:'155574008',concept_id:40316543,domain_id:'Condition',vocabulary_id:'SNOMED',invalid_reason:'U'},
    {label:'Asthma',id:'LA16982-3',concept_id:45877009,domain_id:'Meas Value',vocabulary_id:'LOINC',standard_concept:'S'},
  ]})
  const button = (name:string)=>screen.getByRole('button',{name})
  render(<TerminologyPane active onClose={vi.fn()} request={{database:'ohdsi',query:'Asthma'}}/>)
  await screen.findByRole('option',{name:'OMOP concept ID'})
  await user.click(button('Search'))
  expect(await screen.findByText('Inactive')).toBeVisible()
  await user.click(button('Filter Domain'))
  await user.click(button('Only Condition'))
  await user.click(button('Filter Status'))
  await user.click(button('Only Standard'))
  expect(screen.getByText('1 of 4 loaded rows')).toBeVisible()
  expect(screen.getByText('195967001')).toBeVisible()
  expect(screen.queryByText('J45')).not.toBeInTheDocument()
  expect(post).toHaveBeenCalledOnce()
})
