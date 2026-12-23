import { actionFor } from './MappingAction'
import type { Connection } from './MappingDiagram'

export type Edge = Omit<Connection, 'kind'> & {kind?: string}
export type GraphRule = {path:string; sources:string[]; connections:Edge[]; inherited?:Edge[]; condition?:string}

// Keep one relationship per destination. A shared default and a direct
// assignment in the same rule need not read from the same column.
export function relations(rule: GraphRule, target: string) {
  const links = [...rule.connections,...(rule.inherited || [])]
  if (!links.length) links.push({source:rule.sources.join(', '),target,kind:'Complex mapping'})
  return links.map(link=>{
    const type = actionFor(link.kind || 'Complex mapping')
    const fixed = type==='query' || type==='fixed'
    const source = fixed ? rule.sources[0] : link.source
    const lookup = (link.database ? link.database.toUpperCase() : 'Lookup') + (link.column === 'id' ? ' by ID' : ' by label')
    const action = {
      search: (link.reviewed ? 'Reviewed terms, then ' : '') + lookup,
      query: lookup,
      reviewed:'Reviewed term', combine:'Combine columns', fixed:'Fixed value', complex:'See YAML', read:'Read field',
    }[type]
    const detail = fixed ? '"'+link.source+'"' : link.kind==='Search with aliases' ? link.detail+' or alias' : link.detail
    return {link, shared:!!rule.inherited?.includes(link), source, type, action, detail}
  })
}
