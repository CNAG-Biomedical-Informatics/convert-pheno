import { useState } from 'react'
import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { readFileSync } from 'node:fs'
import { parse } from 'yaml'
import MappingDiagram, { mappingDiagram } from './MappingDiagram'

const text = readFileSync('../t/fixtures/redcap/in/redcap_mapping.yaml', 'utf8')
it('shows biosample rules and respects nested unit defaults and local overrides',()=>{
  const sections = mappingDiagram(text)
  const samples = sections.find(section=>section.path==='beacon.biosamples')!
  expect(samples.rules.map(rule=>rule.sources[0])).toEqual(parse(text).beacon.biosamples.rules.map((rule:{sourceField:string})=>rule.sourceField))
  expect(samples.rules[0].inherited.map(item=>item.target)).toContain('biosamples[].collectionDate')
  expect(samples.rules[0].inherited.map(item=>item.target)).not.toContain('biosamples[].sampleOriginType')
  const [oral,rectal] = sections.find(section=>section.target==='individuals.treatments[]')!.rules
  expect(oral.inherited).toContainEqual(expect.objectContaining({target:'individuals.treatments[].doseIntervals.quantity.unit', source:'Milligram'}))
  expect(rectal.inherited.map(item=>item.target)).not.toContain('individuals.treatments[].routeOfAdministration')
  expect(rectal.connections.find(item=>item.target.endsWith('.routeOfAdministration'))?.detail).toContain('NCIT:C38295')
})

it('edits an input in the grouped table and keeps shared rules and comments intact',()=>{
  const value = `mappingVersion: 2
beacon:
  individuals:
    diseases:
      defaults:
        diseaseCode: {query: {from: value}}
      rules:
        - sourceField: diagnosis # keep
          when: {nonEmpty: true}
          ageOfOnset: {sourceField: age}
`
  const changed=vi.fn()
  render(<MappingDiagram value={value} disabled={false} onChange={changed} onYaml={vi.fn()} onField={vi.fn()}
    sample={{fields:['age','diagnosis','years'],rows:[],limited:false}}/>)
  expect(screen.getByLabelText('All mappings diagram')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Table'}))
  const group = screen.getByRole('button',{name:'Diseases'})
  expect(screen.getByText('Shared')).toBeVisible()
  fireEvent.click(group)
  expect(screen.queryByText('Shared')).toBeNull()
  fireEvent.click(group)
  fireEvent.click(screen.getByRole('button',{name:'Edit mapping: age to individuals.diseases[].ageOfOnset'}))
  fireEvent.change(screen.getByLabelText('Change rule input'),{target:{value:'years'}})
  expect(changed).toHaveBeenCalledWith(value.replace('sourceField: age','sourceField: "years"'))
  fireEvent.click(screen.getByRole('button',{name:'Close rule details'}))
  expect(screen.queryByLabelText('Selected mapping rule')).toBeNull()
})

it('distinguishes record fields, absent and unreferenced columns and shows sampled values', () => {
  const value = `mappingVersion: 2
records:
  visitId: {sourceField: visit}
beacon:
  individuals:
    sex: {sourceField: gender, query: {from: value, aliases: {F: Female}}}
    ethnicity: {sourceField: ancestry}
`
  const sample = {fields: ['visit','gender','extra'], rows: [{visit:'003',gender:'F',extra:'0'}], limited: true}
  render(<MappingDiagram value={value} disabled={false} onYaml={vi.fn()} onChange={vi.fn()} initialField="gender" sample={sample}/>)
  expect(screen.getByText('2 of 3 input columns referenced')).toBeInTheDocument()
  expect(screen.getByLabelText('Sample for gender')).toHaveTextContent('F (1)')
  fireEvent.click(screen.getByText('2 of 3 input columns referenced'))
  fireEvent.click(screen.getByRole('button', {name:'extra'}))
  expect(screen.getByText(/No rule references/)).toBeInTheDocument()
  expect(screen.getByLabelText('Sample for extra')).toHaveTextContent('0 (1)')
  fireEvent.click(screen.getByRole('button', {name:'ancestry'}))
  expect(screen.getByText('Not in the input header')).toBeInTheDocument()
  fireEvent.change(screen.getByLabelText('Source field'), {target:{value:'visit'}})
  expect(screen.getByText(/outside an explicit rule/)).toBeInTheDocument()
})

it('shows nested sources, conditions and aliases without treating aliases as source fields', () => {
  const sections = mappingDiagram(text)
  const disease = sections.find(section => section.path.endsWith('.diseases'))!
  expect(disease.target).toBe('individuals.diseases[]')
  expect(disease.rules[0].sources).toEqual(['diagnosis', 'age_first_diagnosis', 'family_history'])
  expect(disease.rules[0].summary).toBe('Conditional rule · Search with aliases')
  expect(disease.rules[0].connections).toEqual([
    { source: 'diagnosis', target: 'individuals.diseases[].diseaseCode', kind: 'Search with aliases', database: 'ncit', detail: 'Source label' },
    { source: 'age_first_diagnosis', target: 'individuals.diseases[].ageOfOnset', kind: 'Source value' },
    { source: 'family_history', target: 'individuals.diseases[].familyHistory', kind: 'Source value' },
  ])
  expect(sections.find(section => section.path.endsWith('.measurements'))!.defaults).toBe(true)
  expect(mappingDiagram('mappingVersion: 2\nbeacon: [')).toEqual([])
})

it('selects a mapping section and edits a rule through the side panel', () => {
  const changed = vi.fn(), onYaml = vi.fn()
  function Harness() {
    const [value, setValue] = useState(text)
    return <MappingDiagram value={value} disabled={false} onYaml={onYaml} onChange={next => { setValue(next); changed(next) }} />
  }
  render(<Harness />)
  fireEvent.click(screen.getByRole('button', {name: 'By Beacon destination'}))
  fireEvent.change(screen.getByLabelText('Mapping section'), { target: { value: 'beacon.individuals.diseases' } })
  expect(screen.getByRole('button', { name: /Inspect rule 1: diagnosis/ })).toHaveAttribute('aria-pressed', 'true')
  fireEvent.change(screen.getByLabelText('beacon.individuals.diseases.rules.1.ageOfOnset.sourceField'), { target: { value: 'diagnosis_age' } })
  const expected = parse(text)
  expected.beacon.individuals.diseases.rules[0].ageOfOnset.sourceField = 'diagnosis_age'
  expect(parse(changed.mock.lastCall![0])).toEqual(expected)
  fireEvent.click(screen.getByRole('button', { name: 'Edit in YAML' }))
  expect(onYaml).toHaveBeenCalledOnce()
  fireEvent.click(screen.getByRole('button', {name: 'Search mappings'}))
  fireEvent.change(screen.getByLabelText('Find source or destination'), { target: { value: 'ageOfOnset' } })
  expect(screen.getByRole('button', { name: /diagnosis_age to individuals.diseases/ })).toBeInTheDocument()
  fireEvent.change(screen.getByLabelText('Find source or destination'), { target: { value: 'no-such-field' } })
  expect(screen.getByText(/No connections match/)).toBeInTheDocument()
})

it('starts from source fields and shows their rules across destinations', () => {
  const shared = `mappingVersion: 2
beacon:
  individuals:
    sex: {sourceField: reported, query: {from: value}}
    ethnicity: {sourceField: reported, query: {from: value}}
`
  render(<MappingDiagram value={shared} disabled={false} onYaml={vi.fn()} onChange={vi.fn()} />)
  expect(screen.getByRole('button', {name: 'All mappings'})).toHaveAttribute('aria-pressed', 'true')
  fireEvent.click(screen.getByRole('button', {name: 'By source field'}))
  expect(screen.getByLabelText('Source field')).toHaveValue('reported')
  expect(screen.getByRole('button', { name: /reported to individuals.sex/ })).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', { name: /reported to individuals.ethnicity/ }))
  expect(screen.getByLabelText('beacon.individuals.ethnicity.sourceField')).toHaveValue('reported')
  expect(screen.queryByLabelText('Mapping section')).not.toBeInTheDocument()
})

it('shows all mappings, including source-free rules, and filters across destinations', () => {
  render(<MappingDiagram value={`mappingVersion: 2
beacon:
  individuals:
    sex: {sourceField: sex, query: {from: value}}
    ethnicity: {query: Unknown}
`} disabled={false} onYaml={vi.fn()} onChange={vi.fn()} />)
  expect(screen.getByRole('button', {name: 'All mappings'})).toHaveAttribute('aria-pressed', 'true')
  expect(screen.getByRole('heading', {name: 'All mappings'})).toBeInTheDocument()
  expect(screen.getByRole('button', {name: 'Edit mapping: sex to individuals.sex'})).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', {name: 'Edit mapping: Unknown to individuals.ethnicity'}))
  expect(screen.getByLabelText('beacon.individuals.ethnicity.query')).toHaveValue('Unknown')
  expect(screen.queryByLabelText('Find source or destination')).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', {name: 'Search mappings'}))
  fireEvent.change(screen.getByLabelText('Find source or destination'), {target: {value: 'ethnicity'}})
  expect(screen.queryByRole('button', {name: 'Edit mapping: sex to individuals.sex'})).not.toBeInTheDocument()
  expect(screen.getByRole('button', {name: 'Edit mapping: Unknown to individuals.ethnicity'})).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', {name: 'Diagram'}))
  expect(screen.getByLabelText('All mappings diagram')).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', {name: 'Table'}))
  expect(screen.getByRole('button', {name: 'Edit mapping: Unknown to individuals.ethnicity'})).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', {name: 'Close mapping search'}))
  expect(screen.queryByLabelText('Find source or destination')).not.toBeInTheDocument()
  expect(screen.getByRole('button', {name: 'Edit mapping: sex to individuals.sex'})).toBeInTheDocument()
})

it('distinguishes fixed queries from fixed output values and does not expand defaults', () => {
  const sections = mappingDiagram(`mappingVersion: 2
beacon:
  individuals:
    measures:
      defaults: { unit: { query: Gram } }
      rules:
        - sourceField: weight
          assayCode: { query: Body Weight }
          value: { literal: 12 }
`)
  expect(sections[0].rules[0].connections).toEqual([
    { source: 'Body Weight', target: 'individuals.measurements[].assayCode', kind: 'Fixed search text', database: '', detail: 'Same text for every row' },
    { source: '12', target: 'individuals.measurements[].value', kind: 'Fixed value' },
  ])
  expect(sections[0].defaultsYaml).toContain('Gram')
  expect(sections[0].rules[0].inherited[0]).toMatchObject({source:'Gram',target:'individuals.measurements[].unit'})
})

it('changes only the selected query column and opens the corresponding search', () => {
  const onSearch = vi.fn(), changed = vi.fn()
  const original = `mappingVersion: 2
defaults: {ontology: ncit}
beacon:
  individuals:
    diseases:
      rules:
        - sourceField: diagnosis
          diseaseCode:
            query: {from: value} # retained
        - sourceField: other
          diseaseCode: {query: Asthma}
`
  function Harness() {
    const [value,setValue] = useState(original)
    return <MappingDiagram value={value} disabled={false} onYaml={vi.fn()} onSearch={onSearch}
      initialField="diagnosis" onChange={next=>{setValue(next);changed(next)}}/>
  }
  render(<Harness/>)
  const select = screen.getByLabelText('Match by')
  expect(select).toHaveValue('label')
  fireEvent.change(select,{target:{value:'id'}})
  expect(changed.mock.lastCall![0]).toContain('# retained')
  const rules = parse(changed.mock.lastCall![0]).beacon.individuals.diseases.rules
  expect(rules[0].diseaseCode.query).toEqual({from:'value',column:'id'})
  expect(rules[1].diseaseCode.query).toEqual('Asthma')
  fireEvent.click(screen.getByText('Search ncit.db now'))
  expect(onSearch).toHaveBeenCalledWith(expect.objectContaining({database:'ncit',column:'id'}))
  fireEvent.change(screen.getByLabelText('Source field'),{target:{value:'other'}})
  fireEvent.change(screen.getByLabelText('Match by'),{target:{value:'id'}})
  fireEvent.change(screen.getByLabelText('beacon.individuals.diseases.rules.2.diseaseCode.query.literal'),{target:{value:'NCIT:C28397'}})
  expect(parse(changed.mock.lastCall![0]).beacon.individuals.diseases.rules[1].diseaseCode.query)
    .toEqual({literal:'NCIT:C28397',column:'id'})
})
