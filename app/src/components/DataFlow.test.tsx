import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { conversions } from '../../../share/schema/public-conversions.json'
import DataFlow, { flowSteps } from './DataFlow'

it('explains each registered pipeline in order without inserting an intermediate step', () => {
  for (const [id, route] of Object.entries(conversions)) {
    const steps = flowSteps(id)
    expect(steps.map(item=>item.step)).toEqual(route.pipeline)
    expect(steps[0].source).toBe(route.source)
    expect(steps.at(-1)?.target).toBe(route.target)
    steps.forEach((item,i)=>{
      expect(item.text, item.step).toBeTruthy()
      if (i) expect(item.source).toBe(steps[i-1].target)
    })
  }
})

it('shows only the object conversion for a direct export and ignores another route’s report', () => {
  render(<DataFlow conversion="bff2pxf" onReport={vi.fn()} report={{schemaVersion:1,conversion:'csv2pxf',
    stages:[{stage:'bff2pxf',records:[],counts:{},checks:[]}]}}/>)
  expect(screen.getByText('Person or visit snapshot')).toBeVisible()
  expect(screen.getByText('One subject per packet')).toBeVisible()
  expect(screen.queryByText('Internal target')).not.toBeInTheDocument()
  expect(screen.queryByRole('button',{name:'About the intermediate step'})).not.toBeInTheDocument()
  expect(screen.queryByText(/Intermediate step/)).not.toBeInTheDocument()
  expect(screen.queryByText('View report')).not.toBeInTheDocument()
})

it('distinguishes the internal Beacon model from a requested Beacon output', () => {
  const {rerender} = render(<DataFlow conversion="csv2omop" onReport={vi.fn()}/>)
  expect(screen.getByText('Internal target')).toBeVisible()
  expect(screen.getByRole('heading',{name:'Conversion steps'})).toBeVisible()
  const mapping = screen.getByText(/Use the mapping file/)
  expect(mapping).not.toBeVisible()
  fireEvent.click(screen.getByText('1',{selector:'summary span'}))
  expect(mapping).toBeVisible()
  expect(screen.getByText('One object per mapped row')).toBeVisible()
  expect(screen.queryByText(/Intermediate step/)).not.toBeInTheDocument()
  const info = screen.getByRole('button',{name:'About the intermediate step'})
  fireEvent.click(info)
  expect(info).toHaveAttribute('aria-expanded','true')
  expect(screen.getByText('Intermediate step: no BFF file is written.')).toBeVisible()
  fireEvent.click(info)
  expect(screen.queryByText(/Intermediate step/)).not.toBeInTheDocument()
  rerender(<DataFlow conversion="csv2bff" onReport={vi.fn()}/>)
  expect(screen.getByText('One object per mapped row')).toBeVisible()
  expect(screen.queryByRole('button',{name:'About the intermediate step'})).not.toBeInTheDocument()
  expect(screen.queryByText(/Intermediate step/)).not.toBeInTheDocument()
})

it('shows that the same CDISC-ODM subject can contribute several Beacon records', () => {
  render(<DataFlow conversion="cdiscodm2bff" onReport={vi.fn()}/>)
  expect(screen.getByText('One object per study event')).toBeVisible()
})

it('describes the selected OMOP output rather than promising one object per patient', () => {
  const flow = (entities:string[], stream=false) =>
    <DataFlow conversion="omop2bff" entities={entities} stream={stream} onReport={vi.fn()}/>
  const {rerender} = render(flow(['individuals']))
  expect(screen.getByText('One object per person')).toBeVisible()
  rerender(flow(['individuals'],true))
  expect(screen.getByText('Person fragments')).toBeVisible()
  expect(screen.queryByText('One object per person')).not.toBeInTheDocument()
  rerender(flow(['individuals','biosamples'],true))
  expect(screen.getByText(/First fragment/)).toBeVisible()
  rerender(flow(['biosamples']))
  expect(screen.getByText('One object per sample')).toBeVisible()
})
