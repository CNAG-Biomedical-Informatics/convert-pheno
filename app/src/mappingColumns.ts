import { isScalar, isSeq, parseDocument } from 'yaml'
import { patchMapping, type MappingPath } from './mappingEdits'

type Entry = Record<string, unknown>
export type Lookup = {
  path: MappingPath
  from: string
  ontology: string
  literal?: string
  aliases: Record<string, string>
  shared: boolean
  target: string
  direct: boolean
}
export type Link = {
  path: MappingPath
  column: string
  target: string
  kind: 'value' | 'identifier' | 'record' | 'term' | 'missing' | 'unused'
  also: string[]
  lookups: Lookup[]
  condition?: string
  optional?: boolean
}
export type ColumnTrack = {name: string; links: Link[]; present: boolean; populated: boolean}
const map = (v: unknown): v is Entry => typeof v === 'object' && v !== null && !Array.isArray(v)
const field = (v: unknown): v is string => typeof v === 'string' && v !== ''
const skipped = new Set(['query','terms','term','when','aliases','literal','sourceFields','sourceField','primaryKey','defaults'])

export function whenText(when: unknown) {
  if (!map(when)) return undefined
  const conditions = []
  if (when.nonEmpty) conditions.push('not empty')
  if (Array.isArray(when.values)) conditions.push('one of: ' + when.values.join(', '))
  if (Array.isArray(when.notValues)) conditions.push('not one of: ' + when.notValues.join(', '))
  return conditions.join(' and ') || undefined
}

// Describe written selectors, not evaluated results. Shared queries are shown
// separately and cannot be changed from a single column's value editor.
function queries(node: Entry, path: MappingPath, target: string, database: string, shared: boolean): Lookup[] {
  const result: Lookup[] = []
  function walk(value: Entry, at: MappingPath, name: string) {
    const query = value.query
    if (field(query) || map(query)) {
      const aliases: Record<string,string> = Object.create(null)
      if (map(query) && map(query.aliases)) {
        for (const [key,label] of Object.entries(query.aliases)) if (field(label)) aliases[key] = label
      }
      result.push({
        path: [...at,'query'], from: map(query) ? String(query.from || '') : 'literal',
        literal: field(query) ? query : undefined, target:name, aliases, shared,
        ontology: field(value.ontology) ? value.ontology : database,
        direct: !!(value.terms || value.term),
      })
    }
    for (const [key,child] of Object.entries(value)) {
      if (!skipped.has(key) && map(child) && !child.sourceField && !child.sourceFields) {
        walk(child,[...at,key],name+'.'+key)
      }
    }
  }
  walk(node,path,target)
  return result
}

export function columnTracks(text: string, columns: string[]) {
  const doc = parseDocument(text)
  const data = doc.errors.length ? undefined : doc.toJS({maxAliasCount:0})
  if (!map(data) || data.mappingVersion !== 2 || !map(data.beacon)) throw new Error('Open the YAML editor to check this mapping.')
  const source = new Set(columns)
  const links = new Map<string, Link[]>()
  const database = map(data.defaults) && field(data.defaults.ontology) ? data.defaults.ontology : ''
  function add(link: Link) {
    const existing = links.get(link.column) || []
    existing.push(link)
    links.set(link.column,existing)
  }
  function walk(node: Entry, path: MappingPath, target: string, defaults?: Entry) {
    const fields = Array.isArray(node.sourceFields) ? node.sourceFields.filter(field) : []
    if (field(node.sourceField)) fields.push(node.sourceField)
    if (field(node.primaryKey) && !fields.includes(node.primaryKey)) fields.push(node.primaryKey)
    if (fields.length) {
      const lookups = queries(node,path,target,database,false)
      if (defaults) {
        const shared = queries(defaults,[...path.slice(0,-2),'defaults'],target,database,true)
        for (const item of shared) {
          const key = item.path[path.length-1]
          if (!Object.hasOwn(node,key)) lookups.push(item)
        }
      }
      const kind = path[0] === 'records' ? 'record' : target === 'individuals.id' ? 'identifier' :
        lookups.length ? 'term' : 'value'
      for (const column of new Set(fields)) {
        add({column, path, target, kind, also: fields.filter(name => name !== column), lookups,
          condition:whenText(node.when), optional:node.optional === true})
      }
    }
    for (const [key,value] of Object.entries(node)) {
      if (skipped.has(key)) continue
      if (map(value)) {
        const label = key === 'measures' ? 'measurements' : key
        walk(value,[...path,key],target ? target+'.'+label : label)
      }
      if (Array.isArray(value)) value.forEach((rule,index) => {
        if (map(rule)) walk(rule,[...path,key,index],target, map(node.defaults) ? node.defaults : undefined)
      })
    }
  }
  walk(data.beacon,['beacon'],'')
  if (map(data.records)) walk(data.records,['records'],'records')
  const rows: ColumnTrack[] = []
  for (const name of new Set([...columns,...links.keys()])) {
    const row = links.get(name) || []
    rows.push({name, links:row, present:source.has(name), populated:row.length > 0})
  }
  return rows
}

export function uniqueValueQuery(links: Link[], ontology?: string) {
  const choices = links.flatMap(link => link.lookups).filter(item => item.from === 'value' &&
    (!ontology || item.ontology === ontology))
  if (choices.length === 1 && !choices[0].shared && !choices[0].direct) return choices[0]
}

export function changeAlias(text: string, query: Lookup, key: string, label: string) {
  if (query.from !== 'value' || query.shared || query.direct || !key || !label.trim()) throw new Error('Edit this query in YAML.')
  const aliases = [...query.path,'aliases']
  return patchMapping(text, [parseDocument(text).hasIn(aliases)
    ? {path:[...aliases,key], value:label}
    : {path:aliases, value:{[key]:label}}])
}

export function changeColumn(text: string, link: Link, name: string) {
  const doc = parseDocument(text)
  const changes = []
  if (doc.getIn([...link.path,'sourceField']) === link.column) {
    changes.push({path:[...link.path,'sourceField'], value:name})
  }
  if (doc.getIn([...link.path,'primaryKey']) === link.column) {
    changes.push({path:[...link.path,'primaryKey'], value:name})
  }
  const sources = doc.getIn([...link.path,'sourceFields'],true)
  if (isSeq(sources)) {
    if (sources.items.some(item => isScalar(item) && item.value === name)) throw new Error('That column is already used by this rule.')
    sources.items.forEach((item,index) => {
      if (isScalar(item) && item.value === link.column) changes.push({path:[...link.path,'sourceFields',index], value:name})
    })
  }
  if (!changes.length) throw new Error('Use YAML to edit this field.')
  return patchMapping(text,changes)
}
