import { isScalar, isSeq, parseDocument } from 'yaml'
import { patchMapping, type MappingPath, type QueryColumn } from './mappingEdits'

type Entry = Record<string, unknown>
type Assignment = {path: MappingPath; target: string; kind: 'term' | 'terms'}
export type Lookup = {
  path: MappingPath
  from: string
  column: QueryColumn
  ontology: string
  literal?: string
  aliases: Record<string, string>
  shared: boolean
  target: string
  reviewed: string[]
}
export type Link = {
  path: MappingPath
  column: string
  target: string
  kind: 'value' | 'identifier' | 'record' | 'term' | 'missing' | 'unused'
  also: string[]
  lookups: Lookup[]
  assignments: Assignment[]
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
function selectors(node: Entry, path: MappingPath, target: string, database: string, shared: boolean) {
  const lookups: Lookup[] = []
  const assignments: Assignment[] = []
  function walk(value: Entry, at: MappingPath, name: string) {
    if (map(value.term) || map(value.terms)) {
      const kind = map(value.term) ? 'term' : 'terms'
      assignments.push({path:[...at,kind], target:name, kind})
    }
    const query = value.query
    if (field(query) || map(query)) {
      const aliases: Record<string,string> = Object.create(null)
      if (map(query) && map(query.aliases)) {
        for (const [key,label] of Object.entries(query.aliases)) if (field(label)) aliases[key] = label
      }
      lookups.push({
        path: [...at,'query'], from: map(query) && field(query.from) ? query.from : 'literal',
        column: map(query) && query.column === 'id' ? 'id' : 'label',
        literal: field(query) ? query : field(query.literal) ? query.literal : undefined, target:name, aliases, shared,
        ontology: field(value.ontology) ? value.ontology : database,
        reviewed: map(value.terms) ? Object.keys(value.terms) : [],
      })
    }
    for (const [key,child] of Object.entries(value)) {
      if (!skipped.has(key) && map(child) && !child.sourceField && !child.sourceFields) {
        walk(child,[...at,key],name+'.'+key)
      }
    }
  }
  walk(node,path,target)
  return {lookups, assignments}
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
      const {lookups, assignments} = selectors(node,path,target,database,false)
      if (defaults) {
        const shared = selectors(defaults,[...path.slice(0,-2),'defaults'],target,database,true)
        // A per-column dictionary of reviewed terms does not replace the
        // default lookup for values outside that dictionary.
        for (const lookup of shared.lookups) {
          const key = lookup.path[path.length-1]
          const local = node[key]
          if (!Object.hasOwn(node,key)) lookups.push(lookup)
          else if (lookup.path.length === path.length+1 && map(local)) {
            const override = lookups.find(item=>item.target===lookup.target)
            if (override && !override.literal && override.column===lookup.column) {
              override.aliases = Object.assign(Object.create(null), lookup.aliases, override.aliases)
              override.reviewed = [...new Set([...lookup.reviewed,...override.reviewed])]
            } else if (!override && map(local.terms) && !local.term) {
              lookups.push({...lookup, ontology:field(local.ontology) ? local.ontology : lookup.ontology,
                reviewed:[...new Set([...lookup.reviewed,...Object.keys(local.terms)])]})
            }
          }
        }
        assignments.push(...shared.assignments.filter(item=>!Object.hasOwn(node,item.path[path.length-1])))
      }
      const kind = path[0] === 'records' ? 'record' : target === 'individuals.id' ? 'identifier' :
        lookups.length || assignments.length ? 'term' : 'value'
      for (const column of new Set(fields)) {
        add({column, path, target, kind, also: fields.filter(name => name !== column), lookups, assignments,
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

export function uniqueValueQuery(links: Link[], ontology?: string, key?: string, target?: string) {
  const choices = links.flatMap(link => link.lookups
    .filter(query => (!ontology || query.ontology === ontology) && (!target ||
      query.target.replace(/^individuals\./,'') === target.replace(/^measures\./,'measurements.')))
    .map(query => ({link,query})))
  if (choices.length !== 1) return
  const {link,query} = choices[0]
  if (link.also.length || query.from !== 'value' || query.literal ||
    (query.reviewed.length && (!key || query.reviewed.includes(key)))) return
  if (!query.shared) return query
  // Only a value-specific edit may localize a selector inherited from
  // defaults. Never write to the defaults or guess a nested override path.
  if (!key || query.path.length !== link.path.length+1 || query.path.at(-3) !== 'defaults' ||
    typeof link.path.at(-1) !== 'number') return
  return {...query, path:[...link.path,query.path.at(-2)!,'query']}
}

export function changeAlias(text: string, query: Lookup, key: string, value: string) {
  if (!value.trim()) throw new Error('Enter a search value.')
  return editValue(text,query,key,value)
}

export function editValue(text: string, query: Lookup, key: string, value: string | {id:string; label:string}) {
  if (query.from !== 'value' || query.shared || !key || query.reviewed.includes(key)) throw new Error('Edit this query in YAML.')
  const parent = typeof value === 'string' ? [...query.path,'aliases'] : [...query.path.slice(0,-1),'terms']
  return patchMapping(text, [parseDocument(text).hasIn(parent)
    ? {path:[...parent,key], value}
    : {path:parent, value:{[key]:value}}])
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
