import { fireEvent, render, screen, within } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import type { Job } from '../types'
import RunComparison from './RunComparison'

function run(id:string, created:number, matched:number):Job {
  const conversion = 'csv2bff'
  return {
    id, conversion, created, status:'completed', sources:['example.csv','rules.yaml'],
    fingerprints:[{filename:'example.csv', role:'source', sha256:'same'}, {filename:'rules.yaml', role:'mapping',sha256:id}],
    options:{stream:false}, output:{entities:['individuals']},
    result:{warnings:[], artifacts:[], meta:{
      terminologyAudit:{totalDecisions:100, counts:{keep:matched,resolve_or_accept_fallback:100-matched},
        rows:[], previewRows:0, previewLimitPerAction:5, truncated:true, reportArtifactId:'audit', settings:{}},
      conversionReport:{schemaVersion:1,conversion,stages:[{
        stage:conversion, checks:[],counts:{}, resolution:{attempted:100,resolved:matched},
        records:[{source:'Source rows',target:'individuals',input:12,written:12,excluded:0,skipped:0}],
      }]},
    }},
  }
}

const a = run('previous',2,90)
const b = run('current',4,99)
const other = {...run('other',3,20),conversion:'bff2pxf',result:{artifacts:[],warnings:[],meta:{}}}
const failed: Job = {...a, id:'failed',status:'failed',created:3,result:undefined}

function show(jobs:Job[]) {
  const onChoose = vi.fn()
  render(<RunComparison jobs={jobs} current={b} routes={new Map()} onChoose={onChoose}/>)
  return onChoose
}

it('compares the nearest previous completed run of this route, not a different conversion or a failed attempt', () => {
  const choose = show([other, b, run('older',1,20), failed, a])
  expect(screen.getByLabelText('Comparison run')).toHaveValue(a.id)
  expect(screen.getByText('Same input data · Different mappings')).toBeVisible()
  expect(screen.getByRole('row',{name:/Decisions to review/})).toHaveTextContent('-9')
  expect(screen.getByRole('row',{name:/Lookup match rate/})).toHaveTextContent('+9 pts')
  fireEvent.click(screen.getByRole('button',{name:'Differences only'}))
  expect(screen.queryByText('Lookups attempted')).not.toBeInTheDocument()
  expect(screen.getByText('Unresolved')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Swap runs'}))
  expect(choose).toHaveBeenCalledWith(b.id,a.id)
  fireEvent.change(screen.getByLabelText('Comparison run'),{target:{value:other.id}})
  expect(choose).toHaveBeenCalledWith(other.id,b.id)
})

it('keeps JSON summaries in Raw, without exposing participant examples', () => {
  const source = run('source',1,98)
  source.result!.meta.reportExamples = {csv2bff:{0:{input:'private-example',output:'never shown'}}}
  const {container} = render(<RunComparison jobs={[source,b]} current={b} routes={new Map()} onChoose={vi.fn()}/>)
  expect(container.querySelector('pre')).toBeNull()
  fireEvent.click(screen.getByRole('button',{name:'Raw'}))
  const raw = container.querySelectorAll('pre')
  expect(raw).toHaveLength(2)
  expect(JSON.parse(raw[0].textContent!)).toMatchObject({options:{stream:false}, terminology:{keep:98}})
  expect(raw[0]).not.toHaveTextContent('private-example')
  expect(screen.queryByRole('table')).toBeNull()
})

it('does not present a missing audit as zero unresolved terms or match unverified input', () => {
  show([{...a,result:{artifacts:[],warnings:[],meta:{}},fingerprints:[]},b])
  expect(screen.getByText('Input contents not verified · Mapping recorded for B only')).toBeVisible()
  const cells = within(screen.getByRole('row',{name:/Unresolved/})).getAllByRole('cell')
  expect(cells[0]).toHaveTextContent('Not recorded')
  expect(cells[1]).toHaveTextContent('1')
  expect(cells[2]).toBeEmptyDOMElement()
})

it('does not calculate changes across different conversions', () => {
  show([other,b])
  expect(screen.getByText(/Different conversions/)).toBeVisible()
  expect(screen.queryByRole('columnheader',{name:/Change/})).toBeNull()
  expect(screen.queryByRole('button',{name:'Differences only'})).toBeNull()
})
