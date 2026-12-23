import { Pencil } from 'lucide-react'
import DataTable from './DataTable'
import { ActionLabel } from './MappingAction'
import type { Section } from './MappingDiagram'
import type { Field } from './MappingFields'
import { groupName } from './MappingGraph'

import { relations } from './mappingRelations'

export default function MappingTable({groups, selected, onSelect, fields, columns, disabled, onEdit, filter}: {
  groups: Section[]; selected?: string; onSelect: (path: string)=>void
  fields: Field[]; columns?: string[]; disabled: boolean; onEdit: (field: Field, value: string)=>void; filter: string
}) {
  const byPath = new Map(fields.map(field=>[field.path,field]))
  const rows = groups.flatMap(group=>group.rules.flatMap(rule=>{
    return relations(rule,group.target).map((relation,index)=>{
      const path = rule.path+relation.link.target.slice(group.target.length)
      const field = !relation.shared && (byPath.get(path+'.sourceField') || byPath.get(rule.path+'.sourceField'))
      return {group,rule,index,field,...relation}
    })
  }))
  return <DataTable label="Mapping rules" rows={rows} filter={filter} className="mapping-table"
    groupBy={row=>groupName(row.group.target)}
    columns={[
      {label:'Input column',value:row=>row.source},
      {label:'Condition',value:row=>row.rule.condition},
      {label:'Action',value:row=>row.action},
      {label:'Beacon field',value:row=>row.link.target},
      {label:'Setting',value:row=>row.shared?'Shared':'Rule'},
    ]}
    renderRow={({rule,link,index,field,source,type,action,detail,shared})=>
      <tr key={rule.path+':'+index} data-selected={rule.path===selected}>
        <td>
          <button className="mapping-edit" aria-pressed={rule.path===selected} onClick={()=>onSelect(rule.path)}
            aria-label={`Edit mapping: ${link.source} to ${link.target}`}><Pencil/>{source || 'No input'}</button>
          {field && columns && selected === rule.path && source === field.value && index === 0 &&
            <select aria-label="Change rule input" disabled={disabled} value={field.value} onChange={event=>onEdit(field,event.target.value)}>
              {!columns.includes(field.value) && <option>{field.value}</option>}
              {columns.map(column=><option key={column}>{column}</option>)}
            </select>}
        </td>
        <td>{rule.condition && <span className="mapping-when">{rule.sources[0]!==source && rule.sources[0]+' '}{rule.condition}</span>}</td>
        <td><ActionLabel action={type} description={action}/>
          {detail && <small>{detail}</small>}
        </td>
        <td><code>{link.target}</code></td>
        <td>{shared ? <span className="mapping-shared" title="Inherited from the shared defaults">Shared</span> : 'Rule'}</td>
      </tr>}/>
}
