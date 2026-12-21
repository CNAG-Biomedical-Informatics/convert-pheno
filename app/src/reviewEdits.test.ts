import {readFileSync} from 'node:fs'
import {expect, it} from 'vitest'
import {parse} from 'yaml'
import {starterMapping} from './mappingEdits'
import {applyReviewChange, reviewColumn, reviewRule as matchRule} from './reviewEdits'
import type {TerminologyAuditRow} from './types'

const csv = readFileSync('../t/fixtures/csv/in/csv_mapping.yaml','utf8')
const asthma = {id:'NCIT:C28397',label:'Asthma'}
const row: TerminologyAuditRow = {
  review_action:'keep', source_field:'Disease_1', source_label:'Asthma', source_value:'Asthma',
  lookup_query:'Asthma', ontology:'ncit', lookup_column:'label',
}
const diabetes = {...row,source_label:'Diabetes', source_value:'Diabetes', lookup_query:'Diabetes Mellitus'}

function reviewRule(text:string, rows:TerminologyAuditRow[], target?:string) {
  return matchRule(reviewColumn(text,rows[0].source_field),rows,target)
}

it('overrides only one column under shared defaults, even after several corrections',()=>{
  const before = parse(csv).beacon.individuals.diseases
  for (const [first,second] of [[row,diabetes], [diabetes,row]]) {
    let text = csv
    for (const decision of [first,second]) {
      const rule = reviewRule(text,[decision,{...decision, row:8, match_source:'cache'}])!
      text = applyReviewChange(text,{...rule,value:decision===row ? asthma : 'Another label'})
    }
    const after = parse(text).beacon.individuals.diseases
    expect(after.defaults).toEqual(before.defaults)
    expect(after.rules.slice(1)).toEqual(before.rules.slice(1))
    expect(after.rules[0].diseaseCode).toEqual({
      terms:{Asthma:asthma}, query:{from:'value',aliases:{Diabetes:'Another label'}},
    })
    expect(reviewRule(text,[row])).toBeUndefined()
    expect(reviewRule(text,[diabetes])).toBeUndefined()
    expect(reviewRule(text,[{...diabetes,lookup_query:'Another label'}])?.key).toBe('Diabetes')
  }
})

it('matches a REDCap choice by decoded label even if the lookup used its raw ID',()=>{
  const text = starterMapping('redcap','Example','id','Sex').replace('from: value','from: value, column: id')
  const decision = {...row, source_field:'Sex', source_value:'01',source_label:'Female',lookup_query:'01',lookup_column:'id'}
  const rule = reviewRule(text,[decision])!
  const mapping = parse(applyReviewChange(text,{...rule,value:'NCIT:C16576'}))
  expect(mapping.beacon.individuals.sex.query).toEqual({from:'value',column:'id',aliases:{Female:'NCIT:C16576'}})
})

it('does not guess at missing, ambiguous or different-stage selectors',()=>{
  const duplicate = csv.replace('sourceField: Disease_2','sourceField: Disease_1')
  expect(reviewRule(duplicate,[row])).toBeUndefined()
  expect(reviewRule(csv,[row,{...row,source_label:'Other'}])).toBeUndefined()
  for (const change of [{lookup_column:'id'},{source_field:'Other'}, {source_label:''},
    {lookup_query:'Different'}, {ontology:'ohdsi'}, {lookup_query:null}]) {
    expect(reviewRule(csv,[{...row,...change} as TerminologyAuditRow])).toBeUndefined()
  }
  expect(reviewRule('invalid: [',[row])).toBeUndefined()
  expect(reviewRule(csv,[{...row,source_field:'DrugName',lookup_query:'Oral Route of Administration'}])).toBeUndefined()
})

it('uses the report destination when the column also provides a fixed code in the same database',()=>{
  const decision = {...row,source_field:'TobaccoUse',source_label:'Yes',source_value:'Yes',lookup_query:'Yes'}
  expect(reviewRule(csv,[decision])).toBeUndefined()
  expect(reviewRule(csv,[decision],'exposures.exposureCode')).toBeUndefined()
  const rule = reviewRule(csv,[decision],'exposures.unit')!
  const output = parse(applyReviewChange(csv,{...rule,value:'Reviewed label'})).beacon.individuals.exposures
  expect(output.rules[1].unit.query.aliases).toEqual({Yes:'Reviewed label'})
  expect(output.rules[1].exposureCode.query).toBe('Tobacco')
  expect(output.defaults.unit).toEqual({query:{from:'value'}})
})
