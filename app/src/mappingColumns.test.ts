import { expect, it } from 'vitest'
import { parse } from 'yaml'
import { assignColumn, patchMapping, starterMapping } from './mappingEdits'
import { changeAlias, changeColumn, columnTracks, editValue, uniqueValueQuery } from './mappingColumns'

const base = starterMapping('csv','Project #1','pid','sex','visit')

it('starts with the default Beacon version unless another version was selected', () => {
  expect(parse(base).target.schemaVersion).toBe('2.3.0')
  const legacy = starterMapping('redcap','Example','id','sex',undefined,'2.0.0')
  expect(parse(legacy).target.schemaVersion).toBe('2.0.0')
})

it('updates the identifier and its primary key together, preserving other selectors and comments', () => {
  const text = '# Project\n'+base
  const tracks = columnTracks(text,['pid','sex','unused'])
  expect(tracks.find(t=>t.name==='unused')).toMatchObject({present:true,populated:false})
  expect(tracks.find(t=>t.name==='visit')).toMatchObject({present:false,populated:true})
  const link = tracks[0].links[0]
  expect(link).toMatchObject({target:'individuals.id',also:['visit']})
  const result = changeColumn(text,link,'001')
  expect(result.startsWith('# Project\n')).toBe(true)
  expect(parse(result).beacon.individuals.id).toEqual({sourceFields:['001','visit'],primaryKey:'001'})
  expect(parse(result).records.visitId.sourceField).toBe('visit')
  expect(()=>changeColumn(text,link,'visit')).toThrow('already used')
  expect(()=>starterMapping('redcap','study','same','same')).toThrow('different columns')
})

it('adds rules and edits only the chosen label in block, flow and JSON mappings',()=>{
  const text = assignColumn(assignColumn(base,'primary','diseases','ncit'),'other','diseases','ncit')
  for (const original of [text, JSON.stringify(parse(text)), text.replaceAll('\n','\r\n')]) {
    const link = columnTracks(original,['primary'])[0].links[0]
    const query = uniqueValueQuery([link],'ncit')!
    expect(query).toMatchObject({from:'value',ontology:'ncit',target:'individuals.diseases.diseaseCode'})
    const key = 'x: "quoted" #1'
    const withAlias = changeAlias(original,query,key,'First')
    const edited = changeAlias(withAlias,query,key,'Revised')
    const rules = parse(edited).beacon.individuals.diseases.rules
    expect(rules[0].diseaseCode.query.aliases).toEqual({[key]:'Revised'})
    expect(rules[1]).toEqual(parse(original).beacon.individuals.diseases.rules[1])
    expect(changeAlias(edited,query,'__proto__','Test')).toContain('"__proto__": "Test"')
  }
})

it('does not apply single-column changes to shared or ambiguous queries', () => {
  const text = base + '    diseases:\n      defaults:\n        diseaseCode: {query: {from: value}}\n      rules:\n        - {sourceField: diagnosis}\n'
  const [diagnosis, sex] = columnTracks(text,['diagnosis','sex'])
  expect(diagnosis.links[0].lookups[0].shared).toBe(true)
  expect(uniqueValueQuery(diagnosis.links)).toBeUndefined()
  expect(uniqueValueQuery([...sex.links,...sex.links])).toBeUndefined()
  expect(uniqueValueQuery(sex.links,'hpo')).toBeUndefined()
  expect(()=>assignColumn(text,'code','diseases','ncit')).toThrow('shared defaults')
  const direct = columnTracks(base + '      terms: {Female: {id: "NCIT:C16576", label: Female}}\n',['sex'])
  expect(uniqueValueQuery(direct[0].links)).toBeUndefined()
  expect(()=>patchMapping(base.replace('sourceField: "sex"','sourceField: &key "sex"'),
    [{path:['beacon','individuals','sex','sourceField'],value:'changed'}])).toThrow('YAML editor')
})

it('distinguishes a fixed term and a reviewed dictionary from database lookups', () => {
  const text = base + `    diseases:
      rules:
        - sourceField: asthma
          diseaseCode: {term: {id: 'NCIT:C28397', label: Asthma}}
        - sourceField: diagnosis
          diseaseCode: {terms: {Ashtma: {id: 'NCIT:C28397', label: Asthma}}}
`
  const [fixed, listed] = columnTracks(text,['asthma','diagnosis'])
  expect(fixed.links[0]).toMatchObject({kind:'term', assignments:[{kind:'term'}], lookups:[]})
  expect(listed.links[0]).toMatchObject({kind:'term', assignments:[{kind:'terms'}], lookups:[]})
})

it('saves reviewed terms one value at a time without replacing the ID lookup for other rows', () => {
  const original = assignColumn(base,'diagnosis','diseases','ncit','id')
  const lookup = (text:string,key:string) => uniqueValueQuery(columnTracks(text,['diagnosis'])[0].links,'ncit',key)
  const query = lookup(original,'Ashtma')!
  expect(query.column).toBe('id')
  const alias = changeAlias(original,query,'local','NCIT:C2985')
  const asthma = {id:'NCIT:C28397',label:'Asthma'}
  const first = editValue(alias,query,'Ashtma',asthma)
  expect(lookup(first,'Ashtma')).toBeUndefined()
  const second = editValue(first,lookup(first,'Other')!,'Other',{id:'NCIT:C2985',label:'Diabetes Mellitus'})
  expect(parse(second).beacon.individuals.diseases.rules[0].diseaseCode).toEqual({
    ontology:'ncit', query:{from:'value',column:'id',aliases:{local:'NCIT:C2985'}},
    terms:{Ashtma:asthma,Other:{id:'NCIT:C2985',label:'Diabetes Mellitus'}},
  })
})
