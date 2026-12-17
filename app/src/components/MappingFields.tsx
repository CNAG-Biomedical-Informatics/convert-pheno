import { isMap, isScalar, isSeq, parseDocument } from 'yaml'

export type Field = { path: string; parts: string[]; label: string; value: string; start: number; end: number }

export function mappingFields(text: string): { fields: Field[]; references: Set<string>; problem?: string } {
  const doc = parseDocument(text)
  const references = new Set<string>()
  if (doc.errors.length) return { fields: [], references, problem: 'Fix the YAML syntax before using the visual editor.' }
  if (doc.get('mappingVersion') !== 2) return { fields: [], references, problem: 'The visual editor supports mappingVersion: 2.' }
  const fields: Field[] = []
  function walk(node: unknown, path: string[], anchored = false) {
    if (isMap(node)) {
      for (const pair of node.items) {
        if (isScalar(pair.key) && typeof pair.key.value === 'string') {
          walk(pair.value, [...path, pair.key.value], anchored || !!node.anchor)
        }
      }
    } else if (isSeq(node)) {
      node.items.forEach((item, index) => walk(item, [...path, String(index + 1)], anchored || !!node.anchor))
    } else if (isScalar(node) && typeof node.value === 'string' && node.range) {
      const key = path.at(-1)
      const alias = path.at(-2) === 'aliases' && path.at(-3) === 'query'
      const literal = key === 'literal' && path.at(-2) === 'query'
      if (['beacon', 'records'].includes(path[0]) && !alias &&
        (key === 'sourceField' || key === 'primaryKey' || path.at(-2) === 'sourceFields')) references.add(node.value)
      if (anchored || node.anchor || node.tag) return
      const labels: Record<string, string> = { sourceField: 'Source field', query: 'Fixed search text', ontology: 'Ontology database' }
      if ((path[0] === 'beacon' && (key === 'sourceField' || key === 'query' || key === 'ontology' || alias || literal)) || path.join('.') === 'defaults.ontology') {
        fields.push({ path: path.join('.'), parts: path, label: alias ? `Search alias for ${key}` : literal ? labels.query : labels[key!], value: node.value, start: node.range[0], end: node.range[1] })
      }
    }
  }
  walk(doc.contents, [])
  return { fields, references }
}

export function replaceMappingField(text: string, field: Field, value: string): string {
  // Replace only this scalar's source range: comments, advanced rules and formatting stay intact.
  return text.slice(0, field.start) + JSON.stringify(value) + text.slice(field.end)
}

