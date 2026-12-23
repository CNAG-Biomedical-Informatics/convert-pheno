import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import MappingGraph, { describeGraphRule } from './MappingGraph'

it('expands groups, shares source nodes, selects rules and resets zoom', () => {
  const onSelect = vi.fn()
  const { container } = render(<MappingGraph groups={[{path:'sex',target:'individuals.sex',rules:[
    {path:'r1',sources:['sex'],connections:[{source:'sex',target:'individuals.sex'}]},
    {path:'r2',sources:['sex'],connections:[{source:'sex',target:'individuals.sex'}]},
  ]}]} selected="r1" onSelect={onSelect} />)
  expect(screen.queryByRole('button', {name:'Use sex; Rule 1'})).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', {name:'Sex · 2 rules; Expand group'}))
  expect(container.querySelectorAll('.mapping-graph-node.source')).toHaveLength(1)
  fireEvent.click(screen.getByRole('button', {name:'Use sex; Rule 2'}))
  expect(onSelect).toHaveBeenCalledWith('r2')
  fireEvent.click(screen.getByRole('button', {name:'Zoom in'}))
  expect(container.querySelector('g[transform]')).toHaveAttribute('transform', 'translate(0 0) scale(1.3)')
  fireEvent.click(screen.getByRole('button', {name:'Fit'}))
  expect(container.querySelector('g[transform]')).toHaveAttribute('transform', 'translate(0 0) scale(1)')
  fireEvent.keyDown(screen.getByRole('button', {name:'Sex · 2 rules; Collapse group'}), {key:'Enter'})
  expect(screen.queryByRole('button', {name:'Use sex; Rule 1'})).not.toBeInTheDocument()
})

it('describes fixed queries differently from fixed output values', () => {
  expect(describeGraphRule({path:'r',sources:['weight'],connections:[
    {source:'Body Weight',target:'assayCode',kind:'Fixed search text'},
    {source:'12',target:'value',kind:'Fixed value'},
  ]})).toBe('Always search "Body Weight"; Always write 12')
  expect(describeGraphRule({path:'r',sources:['diagnosis'],connections:[
    {source:'diagnosis',target:'diseaseCode',kind:'Search with aliases'},
  ]})).toBe('Search using diagnosis (with aliases)')
})

it('splits a mixed rule into separate relationships with their own colors and targets', () => {
  render(<MappingGraph groups={[{path:'m',target:'individuals.measurements[]',rules:[
    {path:'single',sources:['weight'],connections:[{source:'Body Weight',target:'assayCode',kind:'Fixed search text'}]},
    {path:'mixed',sources:['weight'],connections:[{source:'Body Weight',target:'assayCode',kind:'Fixed search text'},{source:'12',target:'value',kind:'Fixed value'}]},
  ]}]} onSelect={vi.fn()} />)
  const group = screen.getByRole('button', {name:'Measurements · 2 rules; Expand group'})
  expect(group.querySelector('.mapping-graph-action-strip.mapping-action-query')).toBeInTheDocument()
  expect(group.querySelector('.mapping-graph-action-strip.mapping-action-fixed')).toBeInTheDocument()
  fireEvent.click(group)
  expect(screen.getByRole('button', {name:'Always search "Body Weight"; Rule 1'})).toHaveClass('mapping-action-query')
  const search = screen.getByRole('button', {name:'Always search "Body Weight"; Rule 2'})
  const fixed = screen.getByRole('button', {name:'Always write 12; Rule 2'})
  expect(search).toHaveClass('mapping-action-query')
  expect(fixed).toHaveClass('mapping-action-fixed')
  fireEvent.focus(fixed)
  expect(document.querySelectorAll('.mapping-graph-edges .selected')).toHaveLength(2)
  expect(document.querySelector('.mapping-graph-node.target.selected')).toHaveTextContent('value')
  expect(document.querySelector('.mapping-graph-node.target.selected')).not.toHaveTextContent('assayCode')
})
