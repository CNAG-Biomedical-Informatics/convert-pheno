import { useState } from 'react'
import { ArrowRight, ChartColumn, ChevronRight, FileText, Info, TestTubeDiagonal, TriangleAlert, UserRound } from 'lucide-react'
import { conversions, formats } from '../../../share/schema/public-conversions.json'
import type { ConversionReport, ReportStage } from '../types'
import './dataFlow.css'

const descriptions: Record<string,string> = {
  omop: 'Group clinical rows by person_id. Use OMOP concepts to describe the events.',
  csv: 'Use the mapping file to turn columns into individual fields and clinical events.',
  redcap: 'Interpret the exported fields with the data dictionary and mapping file.',
  'cdisc-odm': 'Map each study event separately. A subject with several visits can have several Beacon records.',
  'dataset-json': 'Group domain rows by participant and map their observations.',
  'dataset-xml': 'Read variable definitions from Define-XML and group domain rows by participant.',
  cbioportal: 'Connect sample records to the corresponding patients.',
  fhir: 'Follow Bundle references to group resources by patient.',
  openehr: 'Group compositions for the same patient and map the clinical entries.',
  i2b2: 'Group observations by patient.',
  pcornet: 'Group clinical rows by patient.',
  sentinel: 'Group claims by patient.',
  pxf: 'Map the subject and nested findings to Beacon fields.',
}

function description(source:string, target:string) {
  switch (target) {
    case 'omop': return 'Write a PERSON row and separate event rows linked by person_id. Look up standard concepts in OHDSI.'
    case 'pxf': return 'Map each individual to a Phenopacket. Procedures and treatments become medical actions.'
    case 'csv': return 'Flatten nested fields into columns.'
    case 'jsonf': return 'Replace nested fields with flat keys.'
    case 'jsonld': return 'Represent the object as JSON-LD.'
    default: return descriptions[source]
  }
}

export function flowSteps(id: string) {
  const registry: Record<string,{source:string;target:string;pipeline:string[]}> = conversions
  return registry[id]?.pipeline.map(step => {
    const {source,target} = registry[step]
    return {step,source,target,text:description(source,target)}
  }) ?? []
}

// A nested record can represent a person, a single visit, or just one input row.
type Shape = 'table' | 'tables' | 'records' | 'person' | 'sample' | 'document' | 'flat'
type Visual = {shape:Shape; label:string}

function beaconVisual(source:string, stream:boolean, entities:string[]): Visual {
  if (!entities.length) return {shape:'document', label:'No entities selected'}
  if (source === 'omop' && stream && entities.includes('individuals')) {
    return {shape:'records', label:entities.includes('biosamples') ? 'First fragment + samples' : 'Person fragments'}
  }
  if (entities.length > 1) return {shape:'document', label:entities.length + ' collections'}
  switch (entities[0]) {
    case 'biosamples': return {shape:'sample', label:'One object per sample'}
    case 'datasets': return {shape:'document', label:'Dataset objects'}
    case 'cohorts': return {shape:'document', label:'Cohort objects'}
  }
  switch (source) {
    case 'csv':
    case 'redcap': return {shape:'records', label:'One object per mapped row'}
    case 'pxf': return {shape:'person', label:'One object per packet'}
    case 'cdisc-odm': return {shape:'records', label:'One object per study event'}
    case 'dataset-json':
    case 'dataset-xml': return {shape:'person', label:'One object per participant'}
    case 'omop':
    case 'openehr':
    case 'fhir':
    case 'cbioportal':
    case 'i2b2':
    case 'pcornet':
    case 'sentinel': return {shape:'person', label:'One object per person'}
    default: return {shape:'document', label:'Nested objects'}
  }
}

function modelVisual(id:string, other:string): Visual {
  switch (id) {
    case 'beacon': return other === 'omop' || other === 'pxf'
      ? {shape:'person', label:'Person or visit snapshot'} : {shape:'document', label:'Beacon objects'}
    case 'pxf': return {shape:'person', label:'One subject per packet'}
    case 'fhir': return {shape:'document', label:'Bundled resources'}
    case 'openehr': return {shape:'document', label:'Clinical compositions'}
    case 'cdisc-odm': return {shape:'document', label:'Items by subject'}
    case 'jsonf': return {shape:'flat', label:'Flat objects'}
    case 'jsonld': return {shape:'document', label:'Linked data'}
    default: return formats[id as keyof typeof formats].kind === 'tables'
      ? {shape:'tables', label:'Linked tables'} : {shape:'table', label:'Rows'}
  }
}

function TableGlyph() {
  return <g>
    <rect x="1" y="1" width="92" height="70" rx="6" className="flow-paper"/>
    <path d="M1 17H93 M1 35H93 M1 53H93 M26 1V71 M61 1V71" opacity=".45"/>
    <path d="M2 17V7Q2 2 7 2H87Q92 2 92 7V17Z" fill="currentColor" stroke="none" opacity=".2"/>
    {[26,44,62].map(y=><path key={y} d={'M10 '+y+'h8m17 0h17m18 0h14'} strokeWidth="4"/>)}
  </g>
}

function DiagramIcon({shape}: {shape:Shape}) {
  const Root = shape === 'person' ? UserRound : shape === 'sample' ? TestTubeDiagonal : FileText
  return <svg className="flow-icon" viewBox="0 0 144 96" aria-hidden="true" fill="none"
    stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
    {shape === 'table' ? <g transform="translate(25 12)"><TableGlyph/></g>
      : shape === 'tables' ? <>
        <g transform="translate(5 6) scale(.8)"><TableGlyph/></g>
        <g transform="translate(63 31) scale(.8)"><TableGlyph/></g>
        <path d="M24 64V74Q24 80 30 80H63"/>
        <circle cx="24" cy="64" r="3" fill="currentColor"/>
        <circle cx="63" cy="80" r="3" fill="currentColor"/>
      </> : shape === 'records' || shape === 'flat' ?
        [6,36,66].map(y=><g key={y} transform={'translate(22 '+y+')'}>
          <rect width="100" height="24" rx="6" fill="currentColor" fillOpacity=".06"/>
          {shape === 'records' && <UserRound x="6" y="4" width="16" height="16"/>}
          <path d="M31 9H62 M31 15H48 M70 9H90" strokeWidth="3" opacity=".75"/>
        </g>)
      : <>
        <circle cx="30" cy="48" r="23" fill="currentColor" fillOpacity=".08"/>
        <Root className="flow-root" x="17" y="35" width="26" height="26"/>
        <path d="M53 48H83 M83 17H74Q67 17 67 24V72Q67 79 74 79H83"/>
        {[17,48,79].map(y=><g key={y} transform={'translate(83 '+y+')'}>
          <rect y="-10" width="56" height="20" rx="5" fill="currentColor" fillOpacity=".07"/>
          <circle cx="10" r="2" fill="currentColor"/>
          <path d="M19 0H46" strokeWidth="3.5" opacity=".7"/>
        </g>)}
      </>}
  </svg>
}

function Model({id,caption,visual,children}:{
  id:string; caption:string; visual:Visual; children?:React.ReactNode
}) {
  const model = formats[id as keyof typeof formats]
  return <div className={'flow-model format-' + id}>
    <small>{caption}{children}</small>
    <DiagramIcon shape={visual.shape}/>
    <strong>{model.label}{id==='beacon' && ' (BFF)'}</strong>
    <span>{visual.label}</span>
  </div>
}

function Results({stage}:{stage:ReportStage}) {
  const number = new Intl.NumberFormat()
  const main = stage.records.find(row => ['individuals','PERSON','Phenopackets'].includes(row.target))
  const skipped = stage.records.reduce((n,row)=>n+row.skipped,0)
  const missed = stage.resolution ? stage.resolution.attempted - stage.resolution.resolved : 0
  return <div className="flow-totals">
    {main && <span>{main.source}: {number.format(main.input)} <ArrowRight aria-label="to"/> {main.target}: {number.format(main.written)}</span>}
    {!!skipped && <span className="flow-warning"><TriangleAlert/>{number.format(skipped)} skipped</span>}
    {!!missed && <span className="flow-warning"><TriangleAlert/>{number.format(missed)} unmatched {missed===1?'lookup':'lookups'}</span>}
  </div>
}

export default function DataFlow({conversion,report,onReport,stream=false,entities=['individuals']}:{
  conversion:string; report?:ConversionReport; onReport:(stage:string)=>void
  stream?:boolean; entities?:string[]
}) {
  const steps = flowSteps(conversion)
  const [explain,setExplain] = useState(false)
  const stages = report?.conversion === conversion ? report.stages : []
  if (!steps.length) return <p>Data flow unavailable for this conversion.</p>
  const {source,target} = steps[0]
  const viaBeacon = steps.length > 1 && target === 'beacon'
  return <section className="data-flow">
    <h1>Data flow</h1>
    {stages.some(stage=>Object.keys(stage.truncated ?? {}).length>0) && <p className="flow-warning">Partial results: a processing limit was reached.</p>}
    <figure className="flow-diagram">
      <div className="flow-path">
        <Model id={source} caption="Input" visual={modelVisual(source,target)}/>
        {steps.map(({step,source,target},i)=>{
          const output = i===steps.length-1
          const visual = target === 'beacon' ? beaconVisual(source,stream,output ? entities : ['individuals'])
            : modelVisual(target,source)
          return <div className="flow-leg" key={step}>
            <span className="flow-arrow">
              <span className="report-step-number" aria-hidden="true">{i+1}</span>
              <ArrowRight aria-label="to"/>
            </span>
            <Model id={target} caption={output?'Output':'Internal target'} visual={visual}>
              {!output && target === 'beacon' && <button className="flow-info" type="button"
                aria-label="About the intermediate step" title="About the intermediate step" aria-expanded={explain}
                onClick={()=>setExplain(!explain)}><Info aria-hidden="true"/></button>}
            </Model>
          </div>
        })}
      </div>
      {viaBeacon && explain && <figcaption>Intermediate step: no BFF file is written.</figcaption>}
    </figure>
    <h2>Conversion steps</h2>
    {steps.map(({source,target,text,step},i)=>{
      const stage=stages.find(item=>item.stage===step)
      return <div className="flow-step" key={step}>
        <div>
          <details>
            <summary>
              <span className="report-step-number">{i+1}</span>
              {formats[source as keyof typeof formats].label} <ArrowRight aria-label="to"/> {formats[target as keyof typeof formats].label}
              <ChevronRight aria-hidden="true"/>
            </summary>
            <p>{text}</p>
          </details>
          {stage && <Results stage={stage}/>}
        </div>
        {stage && <button onClick={()=>onReport(step)}><ChartColumn/>View report<ChevronRight/></button>}
      </div>
    })}
  </section>
}
