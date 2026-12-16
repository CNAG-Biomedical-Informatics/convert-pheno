import { useEffect, useState } from 'react'
import { Columns3 } from 'lucide-react'
import { inputPreview } from '../api'
import { profileField, readSample, type Sample } from '../sample'
import type {Preview} from '../types'

export function useMappingSample(handle?: string, separator?: string, existing?: Preview) {
  const [result, setResult] = useState<{id: string; sample?: Sample; error?: string}>()
  const id = JSON.stringify([handle, separator])
  useEffect(() => {
    if (!handle) return
    let current = true
    const load = Promise.resolve(existing ?? inputPreview(handle))
    void load.then(data => {
      if (current) setResult({id, sample: readSample(data, separator)})
    }).catch(() => {
      if (current) setResult({id, error:'Could not sample the source file. You can still edit the mapping.'})
    })
    return () => { current = false }
  }, [handle, separator, existing, id])
  return result?.id === id ? result : undefined
}

export function MappingCoverage({ sample, references, onSelect }: {
  sample: Sample; references: Set<string>; onSelect: (name: string) => void
}) {
  if (!sample.fields.length || sample.note) return <p className="preview-notice">{sample.note || 'No source columns in the preview.'}</p>
  const columns = new Set(sample.fields)
  const unused = sample.fields.filter(name => !references.has(name))
  const absent = [...references].filter(name => !columns.has(name))
  const groups = [{names: unused, title: 'Not referenced'}, {names: absent, title: 'Not in file (may be optional)'}]
  return <details className="mapping-coverage">
    <summary><Columns3 aria-hidden="true" /> {columns.size - unused.length} of {columns.size} input columns referenced
      {absent.length > 0 && <span>{absent.length} not in file</span>}
    </summary>
    <p>Includes columns used to group records. Conditions can leave some values out of the result.</p>
    {groups.map(({names, title}) =>
      names.length > 0 && <div key={title}><strong>{title}</strong>
        <div className="mapping-chips">{names.map(name => <button key={name} onClick={() => onSelect(name)}>{name}</button>)}</div>
      </div>)}
  </details>
}

export function FieldSample({name, sample}: {name: string; sample: Sample}) {
  if (!sample.fields.includes(name)) return <small className="missing-field">Not in the input header</small>
  const {values, missing, distinct} = profileField(sample.rows, name)
  return <div className="field-sample" aria-label={`Sample for ${name}`}>
    <strong>{name}</strong>
    <small>{sample.rows.length} preview rows · {distinct} distinct · {missing} missing</small>
    <div>{values.slice(0, 4).map(({value, count}) => <code key={value} title={value}>{value.slice(0, 42)}{value.length > 42 ? '...' : ''} <small>({count})</small></code>)}</div>
  </div>
}
