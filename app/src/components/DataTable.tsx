import { useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { ArrowDown, ArrowUp, ArrowUpDown, ChevronFirst, ChevronLast, ChevronLeft, ChevronRight, Funnel, X } from 'lucide-react'
import Checklist from './Checklist'
import ColumnFilter, { displayValue } from './ColumnFilter'

type Column<T> = { label: string; key?: string; help?: string; value?: (row: T) => unknown; filterable?: boolean }
type Sort = { key: string; direction: 'ascending' | 'descending' }
type Props<T> = {
  label: string
  rows: T[]
  columns: Column<T>[]
  renderRow: (row: T) => ReactNode
  groupBy?: (row: T) => string
  filter?: string
  className?: string
  scrollClass?: string
  focusColumn?: string
  empty?: string
}

const collator = new Intl.Collator(undefined, {numeric:true, sensitivity:'base'})
function filterValue(value: unknown): string {
  if (value == null) return ''
  return typeof value === 'object' ? JSON.stringify(value) : String(value)
}

function comparable(value: unknown) {
  if (value == null || value === '') return null
  if (typeof value === 'number') return value
  if (typeof value === 'object') return Array.isArray(value) ? value.length : JSON.stringify(value)
  const text = String(value).trim()
  if (/^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i.test(text) && Math.abs(Number(text)) <= Number.MAX_SAFE_INTEGER) return Number(text)
  return text
}

// Sort the filtered preview before paging. Never mutate the source array or
// reassign row identifiers: the inspector and audit refer to the original rows.
export default function DataTable<T>({label,rows,columns,renderRow,filter='',className,scrollClass,empty,focusColumn,groupBy}: Props<T>) {
  const [sort,setSort] = useState<Sort>()
  const [filters,setFilters] = useState(new Map<string,Set<string>>())
  const [pageSize,setPageSize] = useState(25)
  const [collapsed,setCollapsed] = useState<string[]>([])
  const [position,setPosition] = useState({filter, page:0})
  const scroll = useRef<HTMLDivElement>(null)
  const selectedHeader = useRef<HTMLTableCellElement>(null)
  useLayoutEffect(() => {
    const header = selectedHeader.current
    header?.querySelector('button')?.focus({preventScroll:true})
    header?.scrollIntoView?.({block:'nearest', inline:'center'})
  }, [focusColumn])
  const active = columns.flatMap(column=>{
    const key = column.key ?? column.label
    const values = filters.get(key)
    return values && column.value ? [{key, label:column.label, get:column.value, values}] : []
  })
  function matchingRows(except?: string) {
    if (!active.length) return rows
    return rows.filter(row=>active.every(({key,get,values})=>key===except || values.has(filterValue(get(row)))))
  }
  const filtered = matchingRows()
  const pageCount = Math.max(1,Math.ceil(filtered.length/pageSize))
  const page = position.filter === filter ? Math.min(position.page,pageCount-1) : 0
  if (position.filter !== filter || page !== position.page) setPosition({filter,page})
  const start = page * pageSize
  const get = columns.find(column => (column.key ?? column.label) === sort?.key)?.value
  let ordered = filtered
  if (sort && get) {
    const sign = sort.direction === 'ascending' ? 1 : -1
    ordered = filtered.map(row => ({row,key:comparable(get(row))})).sort(({key:a},{key:b}) => {
      if (a === null || b === null) return Number(a === null) - Number(b === null)
      if (typeof a === 'number' && typeof b === 'number') return (a - b) * sign
      if (typeof a !== typeof b) return (typeof a === 'number' ? -1 : 1) * sign
      return collator.compare(String(a),String(b)) * sign
    }).map(entry => entry.row)
  }
  // Keep sorts global. In document order repeat the heading for any group
  // that continues onto another page.
  const groups = new Map<string,T[]>()
  for (const row of ordered.slice(start,start+pageSize)) {
    const key = !sort && groupBy ? groupBy(row) : ''
    if (!groups.has(key)) groups.set(key,[])
    groups.get(key)!.push(row)
  }
  function move(next: number) {
    setPosition({filter,page:next})
    if (scroll.current) scroll.current.scrollTop = 0
  }
  function apply(key: string, values?: Set<string>) {
    const next = new Map(filters)
    if (values) next.set(key,values)
    else next.delete(key)
    setFilters(next)
    move(0)
  }
  return <>
    {active.length>0 && <div className="table-filters" aria-label="Active column filters" role="group">
      <span aria-live="polite">{filtered.length} of {rows.length} loaded rows</span>
      {active.map(({key,label,values})=>{
        const summary = label+': '+(values.size===1 ? displayValue([...values][0]) : values.size+' values')
        return <button type="button" key={key} title={summary} aria-label={'Remove filter on '+label} onClick={()=>apply(key)}>
          <span>{summary}</span><X aria-hidden="true"/>
        </button>
      })}
      {active.length>1 && <button type="button" onClick={()=>{setFilters(new Map()); move(0)}}>Clear all filters</button>}
    </div>}
    <div className={'table-viewport ' + (scrollClass || '')} ref={scroll} role="region" aria-label={label} tabIndex={0}>
      <table className={className} aria-label={label}>
        <thead><tr>{columns.map(column => {
          const key = column.key ?? column.label
          if (!column.value) return <th scope="col" key={key}>{column.label}</th>
          const direction = key === sort?.key ? sort.direction : undefined
          const Icon = direction === 'ascending' ? ArrowUp : direction === 'descending' ? ArrowDown : ArrowUpDown
          const next = !direction ? 'ascending' : direction === 'ascending' ? 'descending' : undefined
          const sortHint = next ? 'Sort ' + next : 'Restore original order'
          const value = column.value
          const applied = filters.get(key)
          return <th scope="col" key={key} aria-sort={direction || 'none'} aria-label={column.label}
            className={key === focusColumn ? 'selected-column' : undefined}
            ref={key === focusColumn ? selectedHeader : undefined}>
            <div className="table-heading" data-filtered={!!applied}>
            <button type="button" className="table-sort" title={column.help ? column.help + '\n' + sortHint : sortHint}
              onClick={() => {setSort(next ? {key,direction:next} : undefined); move(0)}}>
              {column.label}<Icon aria-hidden="true"/>
            </button>
            {column.filterable!==false && <Checklist className="filter" label={'Filter '+column.label} disabled={!rows.length && !applied}
              trigger={<Funnel aria-hidden="true"/>}>
              {close=><ColumnFilter label={column.label} applied={applied}
                values={matchingRows(key).map(row=>filterValue(value(row)))}
                onApply={values=>{apply(key,values); close()}}/>}
            </Checklist>}
            </div>
          </th>
        })}</tr></thead>
        {[...groups].map(([key,items]) => <tbody key={key}>
          {key && <tr className="table-section"><td colSpan={columns.length}>
            <button aria-expanded={!collapsed.includes(key)} onClick={()=>setCollapsed(current=>
              current.includes(key) ? current.filter(item=>item!==key) : [...current,key])}>
              <ChevronRight aria-hidden="true"/>{key}
            </button>
          </td></tr>}
          {!collapsed.includes(key) && items.map(renderRow)}
        </tbody>)}
      </table>
      {!filtered.length && <p className="table-empty">{active.length ? 'No rows match these filters.' : empty}</p>}
    </div>
    {filtered.length>10 && <nav aria-label={label+' pages'} className="table-pager">
      <span aria-live="polite">{start+1}–{Math.min(filtered.length,start+pageSize)} of {filtered.length}</span>
      <label>Rows<select aria-label="Rows per page" value={pageSize} onChange={event => {
        setPageSize(Number(event.target.value)); move(0)
      }}>{[10,25,50,100].map(size=><option key={size}>{size}</option>)}</select></label>
      <button title="First page" aria-label="First page" disabled={!page} onClick={()=>move(0)}><ChevronFirst/></button>
      <button title="Previous page" aria-label="Previous page" disabled={!page} onClick={()=>move(page-1)}><ChevronLeft/></button>
      <span>{page+1} / {pageCount}</span>
      <button title="Next page" aria-label="Next page" disabled={page===pageCount-1} onClick={()=>move(page+1)}><ChevronRight/></button>
      <button title="Last page" aria-label="Last page" disabled={page===pageCount-1} onClick={()=>move(pageCount-1)}><ChevronLast/></button>
    </nav>}
  </>
}
