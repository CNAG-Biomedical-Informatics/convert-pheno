import {fireEvent, render, screen} from '@testing-library/react'
import {expect, it, vi} from 'vitest'
import {readSample, profileField} from '../sample'
import DataView from './DataView'

it('profiles the visible sample without losing codes or folding missing categories', () => {
  const csv = {kind:'csv', text:'id;sex;value\r\n001;"a;b";0\r\n002;;2.5\r\n003;NA;\r\n004;incomplete', truncated:true}
  const sample = readSample(csv, ';')
  expect(sample.rows).toHaveLength(3)
  expect(sample.limited).toBe(true)
  expect(profileField(sample.rows,'id')).toMatchObject({type:'Text', distinct:3, missing:0})
  expect(profileField(sample.rows,'sex')).toMatchObject({type:'Text',distinct:2,missing:1,values:[{value:'a;b',count:1},{value:'NA',count:1}]})
  expect(profileField(sample.rows,'value')).toMatchObject({type:'Number',distinct:2,missing:1})
  expect(readSample(csv, ',').note).toMatch(/separator/)
})

it('bounds large previews and rejects ambiguous headers', () => {
  const text = 'a,b\n' + '1,2\n'.repeat(200) + '2,3'
  expect(readSample({text,kind:'csv',truncated:true}).rows).toHaveLength(100)
  expect(readSample({text:'a,a\n1,2\n',kind:'csv',truncated:false}).note).toMatch(/repeated/)
  expect(readSample({text:'a,b',kind:'csv',truncated:true}).rows).toEqual([])
})

it('distinguishes nested values, empty values, false and absent fields', () => {
  const rows = [{a:[1],b:false,c:null},{a:[1,2],b:true},{b:false}]
  expect(profileField(rows,'a')).toMatchObject({type:'Array',missing:1,distinct:undefined})
  expect(profileField(rows,'b')).toMatchObject({type:'Boolean',missing:0,distinct:2,values:[{value:'false',count:2},{value:'true',count:1}]})
  expect(profileField(rows,'c')).toMatchObject({type:'Empty',missing:3})
})

it('links the profile to the requested source field, not a row number', () => {
  const onMapping = vi.fn()
  render(<DataView preview={{kind:'csv',text:'id,sex\n001,F\n002,M\n003,F\n',truncated:false}} onInspect={vi.fn()} onMapping={onMapping} />)
  fireEvent.click(screen.getByRole('button',{name:'Column summary'}))
  expect(screen.getByLabelText('Column summary')).toHaveTextContent('3 preview rows')
  fireEvent.click(screen.getByRole('button',{name:'sex'}))
  expect(screen.getByLabelText('Values of sex')).toHaveTextContent('F2M1')
  fireEvent.click(screen.getByRole('button',{name:'View mapping for sex'}))
  expect(onMapping).toHaveBeenCalledWith('sex')
  fireEvent.click(screen.getByRole('button',{name:'View sex in table'}))
  expect(screen.getByRole('columnheader',{name:'sex'})).toHaveClass('selected-column')
})

it('opens the right column page and focuses the nested field from Frequent values', () => {
  const row = {...Object.fromEntries(Array.from({length:42}, (_,i) => ['field'+i, i])), diseases:[{id:'D1'}]}
  render(<DataView preview={{kind:'json',text:JSON.stringify([row]),truncated:false}} onInspect={vi.fn()} />)
  fireEvent.change(screen.getByLabelText('Filter preview rows'), {target:{value:'no match'}})
  fireEvent.click(screen.getByRole('button',{name:'Column summary'}))
  fireEvent.change(screen.getByLabelText('Find a column'), {target:{value:'diseases'}})
  fireEvent.click(screen.getByRole('button',{name:'View diseases in table'}))
  const header = screen.getByRole('columnheader',{name:'diseases'})
  expect(header.querySelector('button')).toHaveFocus()
  expect(screen.getByText('View details (1)').closest('td')).toHaveClass('selected-column')
})
