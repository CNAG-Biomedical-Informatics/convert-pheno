import { ArrowRight, BookOpenText, Braces, ChevronDown, CircleCheck, CircleDashed, CirclePause, CircleX, Files, FileText, Folder, GitBranch, History, LoaderCircle, Search, Table2, X } from 'lucide-react'
import type { Conversion, FileHandle, Job } from '../types'

type SourcesProps = {
  files: Record<string,FileHandle[]>; route?: Conversion; hasJson: boolean
  collapsed: Record<string,boolean>; toggle: (group: string) => void; active?: string
  dirty: boolean; onOpen: (role: string, file?: FileHandle) => void
}

export function Sources({files,route,hasJson,active,collapsed,toggle,dirty,onOpen}: SourcesProps) {
  const count = Object.values(files).flat().length + Number(hasJson) + Number(dirty && !files.mapping?.length)
  return <>
    <h3 className="tree-group-title"><button className="tree-disclosure" aria-label="Sources" aria-expanded={!collapsed.sources} aria-controls="source-groups" onClick={()=>toggle('sources')}>
      <ChevronDown/><Files/>Sources<span>{count}</span>
    </button></h3>
    <div id="source-groups" hidden={collapsed.sources}>
      {!count && <p className="tree-empty">Select files or load an example.</p>}
      {hasJson && <button className="tree-file" aria-current={active==='json'} onClick={()=>onOpen('json')}>
        <Braces/><span>{route?.source.label} JSON</span>
      </button>}
      {Object.entries(files).map(([role,items]) => {
        if (!items.length) return null
        const group = 'file:'+role
        const label = route?.input.files.find(file=>file.name===role)?.label || role
        const Icon = role==='mapping' ? GitBranch : role==='dictionary' ? BookOpenText : role==='source' ? Table2 : FileText
        return <div className="source-group" data-role={role} key={role}>
          <button className="tree-label tree-disclosure" aria-expanded={!collapsed[group]} aria-controls={'source-group-'+role} onClick={()=>toggle(group)}>
            <Icon/><span title={label}>{label}</span><ChevronDown/>
          </button>
          <div className="tree-children" id={'source-group-'+role} hidden={collapsed[group]}>
            {items.map(file=><button key={file.id} className="tree-file" aria-current={active===file.id} title={file.filename} onClick={()=>onOpen(role,file)}>
              {file.directory ? <Folder/> : <FileText/>}<span>{file.filename}</span>
              {role==='mapping' && dirty && <i title="Unsaved edits" aria-label="Unsaved edits"/>}
            </button>)}
          </div>
        </div>
      })}
      {dirty && !files.mapping?.length && <button className="tree-file" aria-current={active==='draft'} onClick={()=>onOpen('mapping')}>
        <GitBranch/><span>Mapping draft</span>
      </button>}
    </div>
  </>
}

export function RunsTitle({count,collapsed,toggle}:{count: number;collapsed:boolean;toggle:()=>void}) {
  return <h3 className="tree-group-title"><button className="tree-disclosure" aria-expanded={!collapsed} aria-controls="run-groups" onClick={toggle}>
    <ChevronDown/><History/>Runs<span>{count}</span>
  </button></h3>
}

export function RunFilter({active,query,onChange}:{active:Job[];query:string;onChange:(query:string)=>void}) {
  return <div className="run-filter">
    <label><Search/><input aria-label="Find runs" placeholder="Find a run" value={query} onChange={event=>onChange(event.target.value)}/>
      {query && <button aria-label="Clear run search" onClick={()=>onChange('')}><X/></button>}</label>
    {!!active.length && <small>{active.filter(item=>item.status==='running').length} running · {active.filter(item=>item.status==='queued').length} queued</small>}
  </div>
}

const statusIcons = {completed:CircleCheck, running:LoaderCircle, failed:CircleX, queued:CircleDashed,
  interrupted:CirclePause, cancelled:CircleX, cancelling:CirclePause}

export function RunSummary({job,route,selected,open}:{job:Job; route?:Conversion; selected:boolean; open:()=>void}) {
  const Status = statusIcons[job.status]
  const date = new Date(job.created*1000)
  const time = date.toLocaleString(undefined,{month:'short',day:'numeric',hour:'2-digit',minute:'2-digit'})
  const identity = job.id.slice(0,6)
  return <button aria-pressed={selected} className="tree-run" title={job.conversion+' · '+date.toLocaleString()+' · '+identity}
    aria-label={job.conversion+' '+job.status+' '+time+' '+identity} onClick={open}>
    <strong>{route ? <><span>{route.source.label}</span><ArrowRight/><span>{route.target.label}</span></> : job.conversion}</strong>
    <small><span className={'run-indicator '+job.status}><Status/>{job.status}{job.queuePosition ? ' #'+job.queuePosition : ''}</span>
      <time dateTime={date.toISOString()}>{time}</time></small>
  </button>
}
