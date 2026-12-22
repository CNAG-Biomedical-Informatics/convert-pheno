import { isMap, isScalar, isSeq, parseDocument } from 'yaml'
import registry from '../../share/schema/public-conversions.json'

export type MappingPath = Array<string | number>
export type TableSource = 'csv' | 'redcap'
export type QueryColumn = 'label' | 'id'

const beaconVersions = registry.formats.beacon.output_version

// Read just the header for the draft. The engine validates the file at run time.
export function mappingTarget(text: string) {
  if (!text) return
  const document = parseDocument(text)
  if (document.errors.length) return
  const model = document.getIn(['target', 'model'])
  const version = document.getIn(['target', 'schemaVersion'])
  if (typeof model === 'string' && typeof version === 'string') return {model, version}
}

export function starterMapping(profile: TableSource, project: string, id: string, sex: string, visit?: string, version = beaconVersions.default) {
  if (!beaconVersions.values.includes(version)) throw new Error('Choose a supported Beacon version.')
  if (!project.trim() || !id || !sex || new Set([id, sex, visit].filter(Boolean)).size !== (visit ? 3 : 2)) {
    throw new Error('Enter a project ID and choose different columns for each field.')
  }
  return [
    'mappingVersion: 2',
    'source: {profile: ' + profile + '}',
    `target: {model: beacon, schemaVersion: '${version}'}`,
    'project: {id: ' + JSON.stringify(project.trim()) + ', version: "1"}',
    'defaults: {ontology: ncit}',
    visit ? 'records: {visitId: {sourceField: ' + JSON.stringify(visit) + '}}' : 'records: {}',
    '',
    'beacon:',
    '  individuals:',
    '    id:',
    '      sourceFields: ' + JSON.stringify(visit ? [id,visit] : [id]),
    '      primaryKey: ' + JSON.stringify(id),
    '    sex:',
    '      sourceField: ' + JSON.stringify(sex),
    '      query: {from: value}',
    '',
  ].join('\n')
}

type Change = {path: MappingPath; value: unknown}
const unsafe = 'Use the YAML editor for this rule. The original mapping has not changed.'

// Patch a leaf or append one item without reformatting the rest of the file.
// Reject any edit if parsing the result would change another value.
export function patchMapping(text: string, changes: Change[]) {
  const doc = parseDocument(text)
  if (doc.errors.length || doc.get('mappingVersion') !== 2) throw new Error(unsafe)
  let expected
  try { expected = doc.toJS({maxAliasCount:0}) } catch { throw new Error(unsafe) }
  const edits = changes.map(({path,value}) => {
    const key = path.at(-1)!
    const parent = doc.getIn(path.slice(0,-1), true)
    const node = doc.getIn(path, true)
    if ((!isMap(parent) && !isSeq(parent)) || !parent.range || parent.tag || parent.anchor) throw new Error(unsafe)
    let target = expected
    for (const part of path.slice(0,-1)) {
      if (!target || !Object.hasOwn(target,part)) throw new Error(unsafe)
      target = target[part]
    }
    const encoded = JSON.stringify(value)
    if (node !== undefined) {
      if (!isScalar(node) || typeof node.value !== 'string' || !node.range || node.anchor || node.tag) throw new Error(unsafe)
      if (typeof value !== 'string' && key !== 'query') throw new Error(unsafe)
      target[key] = value
      return {from:node.range[0], to:node.range[1], insert:encoded}
    }
    if (isSeq(parent)) {
      if (key !== parent.items.length) throw new Error(unsafe)
      target.push(value)
    } else {
      if (typeof key !== 'string' || Object.hasOwn(target,key)) throw new Error(unsafe)
      Object.defineProperty(target,key,{value, enumerable:true})
    }
    const pair = typeof key === 'number' ? encoded : JSON.stringify(key) + ': ' + encoded
    if (parent.flow) {
      const end = parent.range[1] - 1
      const comma = parent.items.length && !text.slice(parent.range[0],end).trimEnd().endsWith(',') ? ', ' : ''
      return {from:end, to:end, insert:comma + pair}
    }
    const at = parent.range[1]
    const indent = parent.range[0] - text.lastIndexOf('\n',parent.range[0]-1) - 1
    const line = text.includes('\r\n') ? '\r\n' : '\n'
    const insert = (text[at-1] === '\n' ? '' : line) + ' '.repeat(indent) + (isSeq(parent) ? '- ' : '') + pair + line
    return {from:at, to:at, insert}
  })
  let result = text
  for (const edit of edits.sort((a,b) => b.from - a.from)) {
    result = result.slice(0, edit.from) + edit.insert + result.slice(edit.to)
  }
  const checked = parseDocument(result)
  if (checked.errors.length || JSON.stringify(checked.toJS({maxAliasCount:0})) !== JSON.stringify(expected)) throw new Error(unsafe)
  return result
}

export function changeQueryColumn(text: string, path: MappingPath, column: QueryColumn) {
  const query = parseDocument(text).getIn(path, true)
  if (isScalar(query)) {
    return patchMapping(text, [{path, value:{literal:query.value, column}}])
  }
  if (!isMap(query)) throw new Error(unsafe)
  return patchMapping(text, [{path:[...path,'column'], value:column}])
}

export function assignColumn(text: string, source: string, property: string, ontology: string, column: QueryColumn = 'label') {
  const base = ['beacon','individuals']
  const doc = parseDocument(text)
  const current = doc.getIn([...base,property],true)
  const target = {ontology, query:{from:'value', ...(column==='id' ? {column} : {})}}
  if (property === 'ethnicity' || property === 'geographicOrigin') {
    if (current) throw new Error('This field already has a rule. Select its existing link instead.')
    return patchMapping(text,[{path:[...base,property], value:{sourceField:source,...target}}])
  }
  if (property !== 'diseases' && property !== 'phenotypicFeatures') throw new Error(unsafe)
  const field = property === 'diseases' ? 'diseaseCode' : 'featureType'
  const rule = {sourceField:source, when:{nonEmpty:true}, [field]:target}
  if (!current) return patchMapping(text,[{path:[...base,property], value:{rules:[rule]}}])
  if (!isMap(current)) throw new Error(unsafe)
  const rules = current.get('rules',true)
  if (!isSeq(rules)) throw new Error(unsafe)
  if (current.has('defaults')) throw new Error('This group has shared defaults. Add the new rule in YAML to check how those settings apply.')
  return patchMapping(text,[{path:[...base,property,'rules',rules.items.length],value:rule}])
}
