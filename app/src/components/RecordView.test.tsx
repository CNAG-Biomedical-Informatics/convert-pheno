import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import DataView from './DataView'
import { InspectedObject, ObjectFields } from './RecordView'

it('summarizes the defining term before severity, and keeps zeroes, exclusions and raw JSON',()=>{
  const data = [{id:'001',diseases:[{severity:{label:'Not Available', id:'NA'},diseaseCode:{label:'Asthma',id:'NCIT:C28397'}}],
    phenotypicFeatures:[{excluded:true,featureType:{label:'Seizure',id:'HP:0001250'}}]},
    {id:'002', measurements:[{assayCode:{label:'Test'},measurementValue:{quantity:{value:0,unit:{label:'mg'}}}}]}]
  render(<DataView preview={{kind:'json',text:JSON.stringify(data),data,truncated:false}} onInspect={vi.fn()}/>)
  fireEvent.click(screen.getByRole('button',{name:'Records'}))
  fireEvent.click(screen.getByRole('button',{name:/^diseases/}))
  expect(screen.getByText('Asthma')).toBeVisible()
  expect(screen.queryByText('Not Available')).toBeNull()
  fireEvent.click(screen.getByRole('button',{name:/^phenotypicFeatures/}))
  expect(screen.getByText('Excluded')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Next record'}))
  expect(screen.getByText('002')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:/^measurements/}))
  expect(screen.getByText('0 mg')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Text / JSON'}))
  expect(screen.getByText(JSON.stringify(data))).toBeVisible()
})

it('allows inspection of raw values without losing false, null or empty text',()=>{
  const value = {ok:false,empty:'',missing:null}
  render(<InspectedObject value={value} text={JSON.stringify(value)}/>)
  for (const text of ['false','""','null']) expect(screen.getByText(text)).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Raw'}))
  expect(screen.getByText(JSON.stringify(value))).toBeVisible()
})

it('opens large collections only on request',()=>{
  render(<ObjectFields value={{items:Array.from({length:35},(_,i)=>'item '+i)}}/>)
  expect(screen.queryByText('item 1')).toBeNull()
  fireEvent.click(screen.getByRole('button',{name:/items/}))
  expect(screen.queryByText('item 34')).toBeNull()
  fireEvent.click(screen.getByRole('button',{name:'Show 5 more'}))
  expect(screen.getByText('item 34')).toBeVisible()
})

it('explores the selected record, keeping the term, its exclusion and the original JSON distinct',()=>{
  const data = [{id:'000'},{id:'001',phenotypicFeatures:[
    {excluded:true,severity:{label:'Mild'},featureType:{id:'HP:0001250',label:'Seizure'}},
  ]}]
  render(<DataView preview={{kind:'json',text:JSON.stringify(data),data,truncated:false}} onInspect={vi.fn()}/>)
  fireEvent.click(screen.getByRole('button',{name:'Records'}))
  fireEvent.click(screen.getByRole('button',{name:'Next record'}))
  fireEvent.click(screen.getByRole('button',{name:'Diagram'}))
  expect(screen.getByRole('button',{name:/Explore id .*001/})).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:/Explore phenotypicFeatures .*Excluded .*Seizure/}))
  fireEvent.click(screen.getByRole('button',{name:'Expand diagram'}))
  fireEvent.click(screen.getByRole('button',{name:/Explore #1 .*HP:0001250/}))
  expect(screen.getByRole('button',{name:/Explore severity .*Mild/})).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Close Record diagram'}))
  expect(screen.getByRole('button',{name:/Explore excluded .*true/})).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Record 2'}))
  fireEvent.click(screen.getByRole('button',{name:'Previous record'}))
  expect(screen.getByRole('button',{name:/Explore id .*000/})).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Text / JSON'}))
  expect(screen.getByText(JSON.stringify(data))).toBeVisible()
})

it('pages nested arrays, remembers the parent page, and distinguishes empty or false values',()=>{
  const value = Array.from({length:11}, (_,i)=>({id:'i'+i,empty:'',ok:false,missing:null,measurementValue:{value:0,unit:{label:'mg'}}}))
  render(<InspectedObject name="measurements" value={value}/>)
  fireEvent.click(screen.getByRole('button',{name:'Diagram'}))
  expect(screen.queryByRole('button',{name:/Explore #11/})).toBeNull()
  fireEvent.click(screen.getByRole('button',{name:'Next group'}))
  fireEvent.click(screen.getByRole('button',{name:/Explore #11 .*0 mg/}))
  for (const text of ['false','""','null']) expect(screen.getByText(text)).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:/Explore ok/}))
  expect(screen.getByText('ok · boolean')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Back one level'}))
  fireEvent.click(screen.getByRole('button',{name:'Back one level'}))
  expect(screen.getByText('11 to 11 of 11')).toBeVisible()
  fireEvent.click(screen.getByRole('button',{name:'Previous group'}))
  expect(screen.getByText('1 to 10 of 11')).toBeVisible()
})
