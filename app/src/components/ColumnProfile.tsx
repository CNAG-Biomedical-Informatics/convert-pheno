import { Fragment, useState } from 'react'
import { ChevronDown, ChevronRight, GitBranch, Search, Table2 } from 'lucide-react'
import { profileField, type Sample } from '../sample'
import DataTable from './DataTable'

type Props = { sample: Sample; onMapping?: (field: string) => void; onViewColumn: (field: string) => void }

export default function ColumnProfile({sample, onMapping, onViewColumn}: Props) {
  const [field, setField] = useState('')
  const [filter, setFilter] = useState('')
  const fields = sample.fields.filter(name => name.toLowerCase().includes(filter.trim().toLowerCase()))
  const total = sample.rows.length
  return <section className="column-profile" aria-label="Column summary">
    <div className="profile-summary">
      <div><strong>{sample.fields.length} columns</strong> · {sample.limited ? 'first ' : ''}{total} preview {total === 1 ? 'row' : 'rows'}
        <small>Types are inferred. Empty cells, nulls and absent fields count as missing.</small>
      </div>
      <label className="preview-search"><Search aria-hidden="true"/><input type="search" aria-label="Find a column" placeholder="Find a column" value={filter} onChange={event => setFilter(event.target.value)} /></label>
    </div>
    <DataTable label="Column statistics" scrollClass="profile-scroll" rows={fields} filter={filter} empty="No matching columns."
      columns={[
        {label:'Column',value:name=>name},
        {label:'Type',value:name=>profileField(sample.rows,name).type},
        {label:'Distinct',value:name=>profileField(sample.rows,name).distinct},
        {label:'Missing',value:name=>profileField(sample.rows,name).missing},
        {label:'Frequent values',value:name=>profileField(sample.rows,name).values[0]?.value},
      ]}
      renderRow={name => {
          const {type, missing, distinct, values} = profileField(sample.rows, name)
          const open = name === field
          const viewColumn = <button type="button" className="profile-table-link" aria-label={`View ${name} in table`}
            onClick={() => onViewColumn(name)}><Table2 aria-hidden="true"/>View in table</button>
          return <Fragment key={name}>
            <tr className={open ? 'profile-active' : ''}>
              <th scope="row"><button aria-expanded={open} onClick={() => setField(open ? '' : name)}>
                {open ? <ChevronDown aria-hidden="true" /> : <ChevronRight aria-hidden="true" />}{name}
              </button></th>
              <td><span className="profile-type">{type}</span></td>
              <td>{distinct ?? 'Nested'}</td>
              <td><span className="profile-rate"><meter min="0" max={total} value={missing} aria-label={`Missing ${name} cells`}/>{missing} ({Math.round(100 * missing / total)}%)</span></td>
              <td>{values.slice(0, 3).map(item => item.value.slice(0, 40)).join(', ') || (missing === total ? 'Empty' : viewColumn)}</td>
            </tr>
            {open && <tr className="profile-detail"><td colSpan={5}>
              {onMapping && <button onClick={() => onMapping(name)}><GitBranch aria-hidden="true" />View mapping for {name}</button>}
              {values.length > 0 && <div className="profile-values" aria-label={`Values of ${name}`}>
                {values.map(({value, count}, index) => <div key={index}><code>{value}</code><meter min="0" max={total} value={count} aria-label={`Frequency: ${count}`} /><span>{count}</span></div>)}
              </div>}
              {values.length > 0 && viewColumn}
              {missing === total && <p>No values in these rows.</p>}
            </td></tr>}
          </Fragment>
        }}/>
  </section>
}
