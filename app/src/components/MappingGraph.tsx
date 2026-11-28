import { useId, useRef, useState } from 'react'
import { Maximize, Minus, Plus } from 'lucide-react'
import { ActionLabel, actionFor, type MappingAction } from './MappingAction'

type GraphRule = { path: string; sources: string[]; connections: { source: string; target: string; kind?: string; detail?: string }[] }
export type GraphGroup = { path: string; target: string; rules: GraphRule[] }

export function describeGraphRule(rule: GraphRule): string {
  const descriptions = [...new Set(rule.connections.map(connection => {
    switch (connection.kind) {
      case 'Fixed search text': return `Always search "${connection.source}"`
      case 'Fixed value': return `Always write ${connection.source}`
      case 'Search with aliases': return `Search using ${connection.source} (with aliases)`
      case 'Terminology search': return `Search using ${connection.source}${connection.detail ? ` (${connection.detail})` : ''}`
      case 'Multiple source fields': return `Use fields ${connection.source}`
      default: return `Use ${connection.source}`
    }
  }))]
  return descriptions.join('; ') || `Inspect mapping for ${rule.sources.join(', ') || 'configured values'}`
}

function groupName(target: string) {
  const name = target.split('.').slice(1).join('.').replaceAll('[]', '').replace(/([a-z])([A-Z])/g, '$1 $2')
  return name.charAt(0).toUpperCase() + name.slice(1)
}
function preview(values: string[]) {
  return values.slice(0, 2).join(', ') + (values.length > 2 ? ` +${values.length - 2} more` : '')
}

export default function MappingGraph({ groups, selected, onSelect }: {
  groups: GraphGroup[]; selected?: string; onSelect: (path: string) => void
}) {
  const [expanded, setExpanded] = useState<string[]>([])
  const [zoom, setZoom] = useState(1)
  const [offset, setOffset] = useState({ x: 0, y: 0 })
  const drag = useRef<{ x: number; y: number; ox: number; oy: number } | null>(null)
  const svg = useRef<SVGSVGElement>(null)
  const marker = useId().replaceAll(':', '')
  let height = 40
  const layout = groups.map(group => {
    const open = expanded.includes(group.path)
    const sources = [...new Set(group.rules.flatMap(rule => [...rule.sources, ...rule.connections.map(connection => connection.source)]))]
    const targets = [...new Set(group.rules.flatMap(rule => rule.connections.map(connection => connection.target)))]
    if (!sources.length) sources.push('Configured values / see YAML')
    if (!targets.length) targets.push(group.target)
    const y = height
    height += open ? 60 + Math.max(sources.length, targets.length, group.rules.length) * 76 : 130
    return { group, open, sources, targets, y }
  })
  height = Math.max(height, 220)
  function node(x: number, y: number, label: string, kind: string, action?: () => void, active = false, subtitle?: string, tooltip = label, actionTypes: MappingAction[] = []) {
    return <g key={`${x}-${y}`} className={`mapping-graph-node ${kind}${active ? ' selected' : ''}${actionTypes.length === 1 ? ` mapping-action-${actionTypes[0]}` : ''}`} role={action ? 'button' : undefined} tabIndex={action ? 0 : undefined} aria-label={action ? `${label}${subtitle ? `; ${subtitle}` : ''}` : undefined}
      onPointerDown={event => event.stopPropagation()} onClick={action} onKeyDown={event => { if (action && (event.key === 'Enter' || event.key === ' ')) { event.preventDefault(); action() } }}>
      <title>{tooltip}</title><rect x={x} y={y} width={220} height={56} rx={8} />
      {actionTypes.map((type, index) => <path key={type} className={`mapping-graph-action-strip mapping-action-${type}`} d={`M${x + 8 + index * 204 / actionTypes.length},${y + 2} h${204 / actionTypes.length}`} />)}
      <foreignObject x={x + 10} y={y + 5} width={200} height={46}><div className="mapping-graph-text"><span>{label}</span>{subtitle && <small>{subtitle}<span className="mapping-graph-action-icons">{actionTypes.map(type => <ActionLabel key={type} action={type} compact />)}</span></small>}</div></foreignObject>
    </g>
  }
  function edge(x: number, y: number, tx: number, ty: number, key: string, active: boolean) {
    return <path key={key} className={active ? 'selected' : ''} d={`M${x},${y} C${x + 65},${y} ${tx - 65},${ty} ${tx},${ty}`} markerEnd={`url(#${marker})`} />
  }
  return <section className="mapping-graph" aria-label="All mappings diagram">
    <div className="mapping-graph-tools"><span>Expand a group, then select a rule. Drag the background to pan.</span>
      <button aria-label="Zoom out" onClick={() => setZoom(value => Math.max(.25, value / 1.3))}><Minus aria-hidden="true" /></button>
      <button aria-label="Zoom in" onClick={() => setZoom(value => Math.min(10, value * 1.3))}><Plus aria-hidden="true" /></button>
      <button onClick={() => { setZoom(1); setOffset({x: 0, y: 0}) }}><Maximize aria-hidden="true" />Fit</button>
    </div>
    <svg ref={svg} viewBox={`0 0 940 ${height}`} aria-label="Source to Beacon mapping graph" onPointerDown={event => {
      if (event.button !== 0) return
      drag.current = { x: event.clientX, y: event.clientY, ox: offset.x, oy: offset.y }; event.currentTarget.setPointerCapture(event.pointerId)
    }} onPointerMove={event => {
      if (!drag.current || !svg.current) return
      const matrix = svg.current.getScreenCTM()
      if (matrix) setOffset({ x: drag.current.ox + (event.clientX - drag.current.x) / matrix.a, y: drag.current.oy + (event.clientY - drag.current.y) / matrix.d })
    }} onPointerUp={event => { drag.current = null; if (event.currentTarget.hasPointerCapture(event.pointerId)) event.currentTarget.releasePointerCapture(event.pointerId) }} onPointerCancel={() => { drag.current = null }}>
      <defs><marker id={marker} markerWidth="6" markerHeight="6" refX="6" refY="3" orient="auto"><path d="M0 0 L6 3 L0 6" fill="var(--desk-muted)" /></marker></defs>
      <g transform={`translate(${offset.x} ${offset.y}) scale(${zoom})`}>
        <text x="30" y="20">Sources / configured values</text><text x="360" y="20">Mapping rules</text><text x="690" y="20">Beacon destinations</text>
        {layout.map(({group, open, sources, targets, y}) => <g key={group.path}>
          {node(360, y, `${groupName(group.target)} · ${group.rules.length} ${group.rules.length === 1 ? 'rule' : 'rules'}`, 'group', () => { setExpanded(current => open ? current.filter(path => path !== group.path) : [...current, group.path]); setZoom(1); setOffset({x: 0, y: 0}) }, false, open ? 'Collapse group' : 'Expand group', group.target, [...new Set(group.rules.flatMap(rule => rule.connections.map(connection => actionFor(connection.kind || 'Complex mapping'))))])}
          {!open ? <>
            <g className="mapping-graph-edges">{edge(250, y + 28, 360, y + 28, 'left', false)}{edge(580, y + 28, 690, y + 28, 'right', false)}</g>
            {node(30, y, preview(group.rules.flatMap(rule => rule.sources).length ? [...new Set(group.rules.flatMap(rule => rule.sources))] : sources), 'source', undefined, false, 'Source fields / values', sources.join('\n'))}{node(690, y, preview(targets.map(target => target.split('.').slice(1).join('.'))), 'target', undefined, false, group.target.split('.')[0], targets.join('\n'))}
          </> : <>
            <g className="mapping-graph-edges">{group.rules.flatMap((rule, index) => {
              const ry = y + 60 + index * 76 + 28
              return [
                ...[...new Set([...rule.sources, ...rule.connections.map(connection => connection.source)])].map(source => edge(250, y + 88 + sources.indexOf(source) * 76, 360, ry, `${rule.path}-s-${source}`, rule.path === selected)),
                ...[...new Set(rule.connections.map(connection => connection.target))].map(target => edge(580, ry, 690, y + 88 + targets.indexOf(target) * 76, `${rule.path}-t-${target}`, rule.path === selected)),
              ]
            })}</g>
            {sources.map((source, index) => node(30, y + 60 + index * 76, source, 'source'))}
            {group.rules.map((rule, index) => node(360, y + 60 + index * 76, describeGraphRule(rule).split('; ')[0], 'rule', () => onSelect(rule.path), selected === rule.path, `Rule ${index + 1}${rule.connections.length > 1 ? ` · ${rule.connections.length} destinations` : ''}`, describeGraphRule(rule), rule.connections.length ? [...new Set(rule.connections.map(connection => actionFor(connection.kind || 'Complex mapping')))] : ['complex']))}
            {targets.map((target, index) => node(690, y + 60 + index * 76, target, 'target'))}
          </>}
        </g>)}
      </g>
    </svg>
  </section>
}
