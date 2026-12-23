import { useLayoutEffect, useRef, useState } from 'react'
import { ArrowLeft, Braces, ChevronLeft, ChevronRight, CircleSlash, Hash, Layers, Maximize2,
  Network, Tag, ToggleLeft, Type } from 'lucide-react'
import CopyButton from './CopyButton'
import Modal from './Modal'
import { isObject, literal, recordSummary } from './recordSummary'
import './recordDiagram.css'

type Branch = { name: string; value: unknown }
type Child = Branch & { key: string }
type Step = { key: string; name: string; offset: number }
const pageSize = 10
const icons = { list: Layers, object: Braces, term: Tag, number: Hash, string: Type, boolean: ToggleLeft, null: CircleSlash }

function kind(value: unknown): keyof typeof icons {
  if (Array.isArray(value)) return 'list'
  if (isObject(value)) return typeof value.label === 'string' && typeof value.id === 'string' ? 'term' : 'object'
  if (value === null) return 'null'
  if (typeof value === 'boolean') return 'boolean'
  return typeof value === 'number' ? 'number' : 'string'
}

function size(value: object) {
  const array = Array.isArray(value)
  const n = array ? value.length : Object.keys(value).length
  return n+' '+(array ? 'item' : 'field')+(n === 1 ? '' : 's')
}

function describe(value: unknown): { title: string; detail?: string; excluded?: boolean } {
  if (Array.isArray(value)) {
    if (!value.length) return { title: 'Empty list' }
    const first = value[0]
    const preview = Array.isArray(first) ? { title: size(first) } : describe(first)
    return { ...preview, detail: value.length > 1 ? '+ '+(value.length-1)+' more' : preview.detail }
  }
  if (!isObject(value)) return { title: literal(value) }
  const {label, code, amount, excluded} = recordSummary(value)
  if (label) return { title: label, detail: amount ?? code, excluded }
  if (amount) return { title: amount, excluded }
  const resource = isObject(value.resource) ? value.resource : value
  const id = typeof resource.id === 'string' || typeof resource.id === 'number' ? literal(resource.id) : undefined
  if (typeof resource.resourceType === 'string') return {title: resource.resourceType, detail:id, excluded}
  if (id) return {title: id, detail: size(value), excluded}
  const keys = Object.keys(value)
  const field = keys.find(key => value[key] !== null && typeof value[key] !== 'object')
  if (field) return {title: literal(value[field]), detail: field, excluded}
  return {title: keys.length ? size(value) : 'Empty object', detail: keys.slice(0, 3).join(' · '), excluded}
}

function Branches({nodes, left, onOpen}: {
  nodes: Child[]; left?: boolean; onOpen: (node: Child) => void
}) {
  return <div className={'record-wing'+(left ? ' left' : '')}>
    {nodes.map((node, index) => {
      const {name, value} = node
      const type = kind(value)
      const Icon = icons[type]
      const {title, detail, excluded} = describe(value)
      const full = [name, excluded && 'Excluded', title, detail].filter(Boolean).join(' · ')
      // Each curve starts at the same hub, relative to this node's own row.
      const start = 40 + ((nodes.length-1)/2 - index)*80
      return <div className="record-link" data-kind={type} key={node.key}>
        <svg className="record-wire" aria-hidden="true" viewBox="0 0 100 80" preserveAspectRatio="none">
          <path d={'M0 '+start+' C46 '+start+' 44 40 98 40'} vectorEffect="non-scaling-stroke"/>
        </svg>
        <button type="button" className="record-node" onClick={()=>onOpen(node)} title={full}
          aria-label={'Explore '+full}>
          <span className="node-symbol"><Icon aria-hidden="true"/></span>
          <span className="node-label">
            <span>{name}</span>
            <strong>{excluded && <em>Excluded</em>}{title}</strong>
            {detail && <span className="node-detail">{detail}</span>}
          </span>
          <ChevronRight className="node-next" aria-hidden="true"/>
        </button>
      </div>
    })}
  </div>
}

function Diagram({focus, nodes, onOpen}: {focus: Branch; nodes: Child[]; onOpen: (node: Child) => void}) {
  const ref = useRef<HTMLDivElement>(null)
  const [wide, setWide] = useState(false)
  useLayoutEffect(() => {
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(([entry]) => setWide(entry.contentRect.width >= 535))
    observer.observe(ref.current!)
    return () => observer.disconnect()
  }, [])
  const split = wide && nodes.length > 2 ? Math.floor(nodes.length/2) : 0
  const {value, name} = focus
  const id = isObject(value) ? value.id : undefined
  const term = isObject(value) ? recordSummary(value) : undefined
  const heading = term?.label || (typeof id === 'string' || typeof id === 'number' ? literal(id) : name)
  return <div className="record-canvas" ref={ref}>
    {nodes.length ? <>
      {split > 0 && <Branches nodes={nodes.slice(0,split)} left onOpen={onOpen}/>}
      <div className="record-hub">
        <Network aria-hidden="true"/>
        <strong title={heading}>{heading}</strong>
        <span>{term?.code || size(value as object)}</span>
      </div>
      <Branches nodes={nodes.slice(split)} onOpen={onOpen}/>
    </> : <div className="record-literal">
      <span>{name} · {kind(value)}</span>
      <strong>{describe(value).title}</strong>
      <CopyButton text={JSON.stringify(value)} label="Copy JSON value"/>
    </div>}
  </div>
}

export default function RecordDiagram({value, name}: {value: object; name: string}) {
  const [trail, setTrail] = useState<Step[]>([])
  const [offset, setOffset] = useState(0)
  const [expanded, setExpanded] = useState(false)
  const focus = trail.reduce<unknown>((item, step) => (item as Record<string,unknown>)[step.key], value)
  const array = Array.isArray(focus)
  const keys = isObject(focus) ? Object.keys(focus) : []
  const count = array ? focus.length : keys.length
  const nodes = Array.from({length: Math.min(pageSize, count-offset)}, (_,i) => {
    const index = i + offset
    const key = array ? String(index) : keys[index]
    return {key, name: array ? '#'+(index+1) : literal(key), value: (focus as Record<string,unknown>)[key]}
  })
  const current = trail.at(-1)?.name ?? name
  function back(depth: number) {
    setOffset(trail[depth].offset)
    setTrail(trail.slice(0, depth))
  }
  const content = <section className="record-diagram" aria-label="JSON diagram">
    <div className="record-map-bar">
      {!!trail.length && <button aria-label="Back one level" title="Back one level" onClick={()=>back(trail.length-1)}><ArrowLeft/></button>}
      <div className="record-path" aria-label="Current path">
        {!trail.length ? <span className="record-hint">Select a node to explore</span> :
          [name,...trail.map(step=>step.name)].map((part,i) => i===trail.length ?
          <strong key={i}>{part}</strong> : <button key={i} onClick={()=>back(i)}>{part}<ChevronRight/></button>)}
      </div>
      {!expanded && <button title="Expand diagram" aria-label="Expand diagram" onClick={()=>setExpanded(true)}><Maximize2/></button>}
    </div>
    <Diagram focus={{name:current,value:focus}} nodes={nodes} onOpen={node=>{
      setTrail([...trail,{key:node.key, name:node.name, offset}])
      setOffset(0)
    }}/>
    {count > pageSize && <div className="record-map-pages">
      <button aria-label="Previous group" disabled={!offset} onClick={()=>setOffset(offset-pageSize)}><ChevronLeft/></button>
      {offset+1} to {offset+nodes.length} of {count}
      <button aria-label="Next group" disabled={offset+nodes.length>=count} onClick={()=>setOffset(offset+pageSize)}><ChevronRight/></button>
    </div>}
  </section>
  return expanded ? <Modal title="Record diagram" className="record-expanded" onClose={()=>setExpanded(false)}>
    {content}
  </Modal> : content
}
