import { useId, useRef, useState } from 'react'
import { ChevronRight, Maximize, Minus, Plus } from 'lucide-react'
import { ActionLabel, actionFor, type MappingAction } from './MappingAction'

import { relations, type GraphRule } from './mappingRelations'

export type GraphGroup = { path: string; target: string; rules: GraphRule[] }
type Selection = {selected?: string; onSelect: (path: string) => void}

function links(rule: GraphRule) {
  return [...rule.connections,...(rule.inherited || [])]
}
function actions(rule: GraphRule): MappingAction[] {
  const values = links(rule).map(link => actionFor(link.kind || 'Complex mapping'))
  return values.length ? [...new Set(values)] : ['complex']
}

export function describeGraphRule(rule: GraphRule): string {
  const descriptions = [...new Set(links(rule).map(connection => {
    switch (connection.kind) {
      case 'Fixed search text': return `Always search "${connection.source}"`
      case 'Reviewed term': return connection.detail || 'Reviewed term'
      case 'Fixed value': return `Always write ${connection.source}`
      case 'Search with aliases': return `Search using ${connection.source} (with aliases)`
      case 'Terminology search': return `Search using ${connection.source}${connection.detail ? ` (${connection.detail})` : ''}`
      case 'Multiple source fields': return `Use fields ${connection.source}`
      default: return `Use ${connection.source}`
    }
  }))]
  return descriptions.join('; ') || `Inspect mapping for ${rule.sources.join(', ') || 'configured values'}`
}


export function groupName(target: string) {
  const name = (target.includes('.') ? target.split('.').slice(1).join('.') : target)
    .replaceAll('[]', '').replace(/([a-z])([A-Z])/g, '$1 $2')
  return name === 'id' ? 'Individual ID' : name.charAt(0).toUpperCase() + name.slice(1)
}

const labels = {
  read:'Read field', combine:'Combine', search:'Lookup', query:'Search fixed text',
  reviewed:'Reviewed term', fixed:'Fixed value', complex:'YAML',
}

// A rule contributes one unit of width even if it includes several actions.
function strands(group: GraphGroup) {
  const weights = new Map<MappingAction,number>()
  for (const rule of group.rules) {
    const types = actions(rule)
    for (const type of types) weights.set(type, (weights.get(type) || 0) + 1/types.length)
  }
  return [...weights]
}

function Ribbon({group, largest}: {group: GraphGroup; largest: number}) {
  const paths = strands(group)
  const height = paths.length * 22
  const scale = 17 / largest
  const top = (height - group.rules.length * scale) / 2
  return <span className="mapping-ribbon">
    {[false,true].map(reverse => {
      let y = top
      return <svg key={String(reverse)} aria-hidden="true" viewBox={`0 0 100 ${height}`} preserveAspectRatio="none">
        {paths.map(([type,weight], index) => {
          const width = weight * scale
          const end = y + width / 2
          y += width
          return <path key={type} className={'mapping-graph-action-strip mapping-action-'+type}
            d={`M0,${end} C48,${end} 52,${11+index*22} 100,${11+index*22}`}
            style={{strokeWidth:Math.max(1.6,width)}}/>
        })}
      </svg>
    })}
    <span>{paths.map(([type])=><ActionLabel key={type} action={type} description={labels[type]}/>)}</span>
  </span>
}

export default function MappingGraph({groups, selected, onSelect}: {groups: GraphGroup[]} & Selection) {
  const [expanded, setExpanded] = useState<string[]>([])
  const largest = Math.max(1,...groups.map(group=>group.rules.length))
  return <section className="mapping-graph" aria-label="All mappings diagram">
    <div className="mapping-lane-head"><span>Input columns</span><span>Actions</span><span>Beacon destination <span>Rules</span></span></div>
    {groups.map(group => {
      const open = expanded.includes(group.path)
      const sources = [...new Set(group.rules.flatMap(rule=>rule.sources))]
      const count = group.rules.length
      const title = groupName(group.target)
      const toggle = () => setExpanded(current => open ? current.filter(path => path !== group.path) : [...current,group.path])
      return <div key={group.path} className="mapping-lane">
        <button className="mapping-lane-toggle" aria-expanded={open}
          aria-label={`${title} · ${count} ${count===1?'rule':'rules'}; ${open?'Collapse':'Expand'} group`}
          onClick={toggle} onKeyDown={event=>{if(event.key==='Enter'){event.preventDefault();toggle()}}}>
          <span className="mapping-lane-sources" title={sources.join('\n')}>
            {sources.slice(0,2).map(name=><code key={name}>{name}</code>)}
            {!sources.length && <small>Configured values</small>}
            {sources.length>2 && <small>+{sources.length-2}</small>}
          </span>
          <Ribbon group={group} largest={largest}/>
          <span className="mapping-lane-end"><ChevronRight/><span>{title}
            <small>{group.target}</small></span><b>{count}</b></span>
        </button>
        {open && <RuleGraph group={group} selected={selected} onSelect={onSelect}/>}
      </div>
    })}
    <small className="mapping-key">Wider bands mean more rules, not more records.</small>
  </section>
}

// Share adjacent nodes, not distant ones. This keeps even very long lists
// readable without drawing lines across unrelated rules.
function endpoints(names: string[]) {
  const groups: {name:string; start:number; end:number}[] = []
  names.forEach((name,index)=>{
    const last = groups.at(-1)
    if (last?.name === name && last.end-last.start < 3) last.end = index
    else groups.push({name,start:index,end:index})
  })
  return groups
}

function RuleGraph({group,selected,onSelect}: {group:GraphGroup} & Selection) {
  const [hover,setHover] = useState<number>()
  const [zoom, setZoom] = useState(1)
  const [offset, setOffset] = useState({ x: 0, y: 0 })
  const drag = useRef<{ x: number; y: number; ox: number; oy: number } | null>(null)
  const svg = useRef<SVGSVGElement>(null)
  const marker = useId().replaceAll(':', '')
  const rows = group.rules.flatMap((rule,index)=>relations(rule,group.target).map(relation=>({
    ...relation, rule, number:index+1,
  })))
  const height = rows.length*76 + 28
  const active = (i:number) => hover === undefined ? rows[i].rule.path===selected : hover===i

  function ends(side:'source'|'target') {
    const left = side==='source'
    const x = left ? 16 : 680
    return endpoints(rows.map(row=>left ? row.source || 'Configured value' : row.link.target)).map(({name,start,end})=>{
      const y = 28+(start+end)*38
      const indices = Array.from({length:end-start+1},(_,i)=>i+start)
      return <g key={start}>
        <g className="mapping-graph-edges">{indices.map(i=>{
          const a = left ? y+30 : 58+i*76, b = left ? 58+i*76 : y+30
          return <path key={i} className={active(i)?'selected':''}
            d={`M${left?260:592},${a} c48,0 40,${b-a} 88,${b-a}`} markerEnd={`url(#${marker})`}/>
        })}</g>
        <g className={`mapping-graph-node ${side}${indices.some(active)?' selected':''}`}>
          <title>{name}</title><rect x={x} y={y} width={244} height={60} rx={7}/>
          <foreignObject x={x+9} y={y+4} width={226} height={52}>
            <div className="mapping-graph-text"><span>{name}</span></div>
          </foreignObject>
        </g>
      </g>
    })
  }
  return <div className="mapping-expanded">
    <div className="mapping-graph-tools"><span>Select a rule to edit it.</span>
      <button aria-label="Zoom out" onClick={()=>setZoom(value=>Math.max(.25,value/1.3))}><Minus/></button>
      <button aria-label="Zoom in" onClick={()=>setZoom(value=>Math.min(10,value*1.3))}><Plus/></button>
      <button onClick={()=>{setZoom(1);setOffset({x:0,y:0})}}><Maximize/>Fit</button>
    </div>
    <div className="mapping-graph-scroll">
    <svg ref={svg} style={{aspectRatio:'940 / '+height}} viewBox={`0 0 940 ${height}`} aria-label="Source to Beacon mapping graph" onPointerDown={event => {
      if (event.button !== 0) return
      drag.current = { x: event.clientX, y: event.clientY, ox: offset.x, oy: offset.y }; event.currentTarget.setPointerCapture(event.pointerId)
    }} onPointerMove={event => {
      if (!drag.current || !svg.current) return
      const matrix = svg.current.getScreenCTM()
      if (matrix) setOffset({ x: drag.current.ox + (event.clientX - drag.current.x) / matrix.a, y: drag.current.oy + (event.clientY - drag.current.y) / matrix.d })
    }} onPointerUp={event => { drag.current = null; if (event.currentTarget.hasPointerCapture(event.pointerId)) event.currentTarget.releasePointerCapture(event.pointerId) }} onPointerCancel={() => { drag.current = null }}>
      <defs><marker id={marker} markerWidth="6" markerHeight="6" refX="6" refY="3" orient="auto"><path d="M0 0 L6 3 L0 6" fill="var(--desk-muted)" /></marker></defs>
      <g transform={`translate(${offset.x} ${offset.y}) scale(${zoom})`}>
        <text x="16" y="17">Source</text><text x="348" y="17">Relationship</text><text x="680" y="17">Beacon field</text>
        {ends('source')}{ends('target')}
        {rows.map(({rule,link,number,type,action,detail,shared},i)=>{
          const y = 28+i*76
          const label = describeGraphRule({...rule,connections:[link],inherited:[]})
          const subtitle = 'Rule '+number+(shared?' · Shared':'')+(rule.condition?' · Conditional':'')
          return <g key={i} role="button" tabIndex={0} aria-label={label+'; '+subtitle}
            className={`mapping-graph-node rule mapping-action-${type}${active(i)?' selected':''}`}
            onPointerEnter={()=>setHover(i)} onPointerLeave={()=>setHover(undefined)}
            onFocus={()=>setHover(i)} onBlur={()=>setHover(undefined)}
            onPointerDown={event=>event.stopPropagation()} onClick={()=>onSelect(rule.path)}
            onKeyDown={event=>{if(event.key==='Enter'||event.key===' '){event.preventDefault();onSelect(rule.path)}}}>
            <title>{[label,rule.condition,link.target].filter(Boolean).join(' · ')}</title>
            <rect x={348} y={y} width={244} height={60} rx={7}/>
            <foreignObject x={357} y={y+4} width={226} height={52}>
              <div className="mapping-graph-text">
                <span>{action}{detail && ': '+detail}</span>
                <small>{subtitle}<span className="mapping-graph-action-icons"><ActionLabel action={type} compact/></span></small>
              </div>
            </foreignObject>
          </g>
        })}
      </g>
    </svg>
    </div>
  </div>
}
