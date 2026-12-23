import { useEffect, useId, useRef, useState } from 'react'
import { basicSetup } from 'codemirror'
import { EditorState, Compartment } from '@codemirror/state'
import { EditorView, keymap } from '@codemirror/view'
import { indentWithTab, undo, redo, undoDepth, redoDepth, isolateHistory } from '@codemirror/commands'
import { yaml } from '@codemirror/lang-yaml'
import { indentUnit, HighlightStyle, syntaxHighlighting } from '@codemirror/language'
import { tags } from '@lezer/highlight'
import { openSearchPanel } from '@codemirror/search'
import { setDiagnostics } from '@codemirror/lint'
import { Check, Save, Search, GitBranch, Braces, Undo2, Redo2, Columns3, Eye } from 'lucide-react'
import MappingDiagram from './MappingDiagram'
import ColumnMapper from './ColumnMapper'
import '../mappingConsole.css'
import { useMappingSample } from './MappingSample'
import {post} from '../api'
import {auditLookup} from '../termLookup'
import type {Preview, MappingTestResult, TerminologyAuditRow} from '../types'
import {applyReviewChange, reviewColumn, reviewRule, reviewSearch} from '../reviewEdits'
import MappingResults, {reviewCount, sampleSummary} from './MappingResults'
import type {TermSearchRequest} from './TermSearch'

export function errorLine(message: string): number | undefined {
  const found = message.match(/\bline\s*:\s*(\d+)|\bline\s+(\d+)\s*,?\s+column/i)
  const line = Number(found?.[1] || found?.[2])
  return line > 0 ? line : undefined
}
export default function MappingEditor({ value, filename, dirty, onChange, onValidate, onSave, initialField, sourceHandle, separator, preview, source, dictionaryHandle, sampleOptions, onSearch, suspended }: {
  onSearch?:(request:TermSearchRequest)=>void; suspended?:boolean
  value: string; filename?: string; dirty: boolean; onChange: (value: string) => void
  onValidate: (value: string, headers?: string[]) => Promise<() => void>; onSave: (value: string) => Promise<string | null>
  initialField?: string; sourceHandle?: string; separator?: string; preview?: Preview; source?: string
  dictionaryHandle?: string; sampleOptions?: Record<string,unknown>
}) {
  const sampleState = useMappingSample(sourceHandle, separator, preview)
  const sample = sampleState?.sample
  const host = useRef<HTMLDivElement>(null)
  const editor = useRef<EditorView>(null)
  const change = useRef(onChange); change.current = onChange
  const editable = useRef(new Compartment())
  const [operation, setOperation] = useState<'test'|'check'|'save'>()
  const busy = Boolean(operation)
  const [problem, setProblem] = useState('')
  const [notice, setNotice] = useState('')
  const [line, setLine] = useState<number>()
  const tabular = source === 'csv' || source === 'redcap'
  const columns = Boolean(sourceHandle && tabular)
  const context = JSON.stringify([source,sourceHandle,dictionaryHandle,separator,sampleOptions])
  const [tested,setTested] = useState<{text:string; context:string; result:MappingTestResult}>()
  const [review,setReview] = useState<{field?:string}>()
  const result = tested?.context===context && tested.text===value ? tested.result : undefined
  const needsDictionary = source==='redcap' && !dictionaryHandle
  const [selectedField,setSelectedField] = useState(initialField)
  const [focusColumn,setFocusColumn] = useState(false)
  const currentField = selectedField ?? sample?.fields[0]
  const [chosenView, setView] = useState<'columns' | 'yaml' | 'visual'>()
  const view = chosenView === 'columns' && !columns ? 'yaml' : chosenView ?? (columns ? 'columns' : 'yaml')
  const [history, setHistory] = useState({ undo: 0, redo: 0 })
  const tabId = useId()
  const views = [
    { id: 'visual', label: columns ? 'Rule details' : 'Visual editor', Icon: GitBranch },
    { id: 'yaml', label: columns ? 'YAML' : 'YAML editor', Icon: Braces },
  ] as const
  function createState(doc: string) {
    return EditorState.create({doc, extensions: [
      basicSetup, yaml(), indentUnit.of('  '), keymap.of([indentWithTab]),
      editable.current.of(EditorView.editable.of(true)),
      syntaxHighlighting(HighlightStyle.define([
        {tag: [tags.propertyName, tags.attributeName], color: 'var(--desk-accent)'},
        {tag: [tags.string], color: 'var(--desk-success)'},
        {tag: [tags.number, tags.bool, tags.null], color: 'var(--desk-warning)'},
        {tag: tags.comment, color: 'var(--desk-muted)', fontStyle: 'italic'},
      ])),
      EditorView.contentAttributes.of({'aria-label': 'Mapping editor', 'aria-multiline': 'true', role: 'textbox'}),
      EditorView.updateListener.of((update) => {
        if (update.docChanged) { change.current(update.state.doc.toString()); setProblem(''); setNotice(''); setLine(undefined); setHistory({undo: undoDepth(update.state), redo: redoDepth(update.state)}) }
      }),
    ]})
  }
  useEffect(() => {
    const view = new EditorView({state: createState(value), parent: host.current!})
    editor.current = view
    return () => { view.destroy(); editor.current = null }
  }, [])
  useEffect(() => {
    if (editor.current) editor.current.dispatch(setDiagnostics(editor.current.state, []))
    if (editor.current && editor.current.state.doc.toString() !== value) {
      // Loading another document must not let Undo restore the previous mapping.
      editor.current.setState(createState(value)); setProblem(''); setNotice(''); setLine(undefined); setHistory({undo: 0, redo: 0})
    }
  }, [value])
  useEffect(() => { editor.current?.dispatch({effects: editable.current.reconfigure(EditorView.editable.of(!busy))}) }, [busy])
  function editVisual(text: string) {
    const cm = editor.current
    if (!cm || busy) return
    const previous = cm.state.doc.toString()
    text = text.replace(/\r\n?/g, '\n')
    if (previous === text) return
    // Both editors use CodeMirror's history. Only the changed range is replaced,
    // so visual edits preserve unrelated text and YAML cursor positions.
    let start = 0, end = previous.length, nextEnd = text.length
    while (start < end && start < nextEnd && previous[start] === text[start]) start++
    while (end > start && nextEnd > start && previous[end - 1] === text[nextEnd - 1]) { end--; nextEnd-- }
    cm.dispatch({changes: {from: start, to: end, insert: text.slice(start, nextEnd)}, annotations: isolateHistory.of('full')})
  }
  function showColumn(name:string) {
    setReview(undefined); setSelectedField(name); setView('columns')
  }
  function inspectTerm(row: TerminologyAuditRow) {
    if (!row.ontology || !sample) return
    const rule = reviewRule(reviewColumn(value,row.source_field),[row])
    onSearch?.(rule ? reviewSearch(row,rule,change=>{
      editVisual(applyReviewChange(value,change))
      showColumn(change.field)
    }) : auditLookup(row))
  }
  async function action(kind: 'check'|'save'|'test', inline = false) {
    if (busy) return
    setOperation(kind); setProblem(''); setNotice(''); setLine(undefined)
    editor.current?.dispatch(setDiagnostics(editor.current.state, []))
    try {
      if (kind==='save') {
        const saved = await onSave(value)
        if (saved) setNotice(`Saved to ${saved}. ${dirty ? 'Choose Validate mapping before running.' : ''}`)
        return
      }
      if (columns && (!sample?.fields.length || sample.note)) {
        throw new Error(sample?.note || 'Could not check the input header. Select the source file again.')
      }
      const headers = columns ? sample?.fields : undefined
      const apply = headers ? await onValidate(value, headers) : await onValidate(value)
      if (kind==='test') {
        setTested(undefined)
        const result = await post<MappingTestResult>('/api/mappings/preview',{
          profile:source,source:sourceHandle,text:value,reportExamples:true, ...(source==='redcap'?{dictionary:dictionaryHandle}:{}),
          options:{...sampleOptions,...(separator?{separator}:{})},
        })
        if (dirty) apply()
        setTested({context,text:value,result})
        if (!inline) setReview({})
      } else {
        apply()
        setNotice(`Mapping is valid. ${headers ? 'Input columns checked.' : 'Schema checked only.'} No data converted. The next run will use this draft.`)
      }
    } catch (reason) {
      const message = (reason as Error).message
      setProblem(message)
      const at = errorLine(message)
      if (editor.current && at && at <= editor.current.state.doc.lines) {
        setLine(at)
        const location = editor.current.state.doc.line(at)
        editor.current.dispatch(setDiagnostics(editor.current.state, [{from: location.from, to: location.to, severity: 'error', message}]))
      }
    } finally { setOperation(undefined) }
  }
  return <section className="mapping-pane">
    <div className="mapping-toolbar">
      <div className="mapping-identity"><div><h1>Mapping file</h1><small title={filename}>{filename || 'New mapping'}</small></div></div>
    {columns && <button className="advanced-mapping" onClick={()=>{setFocusColumn(false); setView(view === 'columns' ? 'visual' : 'columns')}}>
      {view === 'columns' ? <><GitBranch aria-hidden="true" />Advanced editor</> : <><Columns3 aria-hidden="true" />Back to columns</>}
    </button>}
    {view !== 'columns' && <div className="mapping-tabs" role="tablist" aria-label="Mapping views">
      {views.map(({id, label, Icon}, index) => <button key={id} role="tab" id={`${tabId}-${id}-tab`} aria-controls={`${tabId}-${id}-panel`} aria-selected={view === id} tabIndex={view === id ? 0 : -1} onClick={() => setView(id)} onKeyDown={event => {
        const next = event.key === 'ArrowRight' ? (index + 1) % views.length : event.key === 'ArrowLeft' ? (index + views.length - 1) % views.length : event.key === 'Home' ? 0 : event.key === 'End' ? views.length - 1 : -1
        if (next < 0) return
        event.preventDefault()
        document.getElementById(`${tabId}-${views[next].id}-tab`)?.focus()
        setView(views[next].id)
      }}><Icon aria-hidden="true" />{label}</button>)}
    </div>}
      <div className="mapping-history-actions" role="group" aria-label="Mapping edit history">
      <button aria-label="Undo mapping edit" title="Undo mapping edit" disabled={busy || !history.undo} onClick={() => { if (editor.current) undo(editor.current) }}><Undo2 aria-hidden="true" /></button>
      <button aria-label="Redo mapping edit" title="Redo mapping edit" disabled={busy || !history.redo} onClick={() => { if (editor.current) redo(editor.current) }}><Redo2 aria-hidden="true" /></button>
      </div>
      <div className="mapping-document-actions">
      <button className={columns && !needsDictionary ? 'check-only' : dirty ? 'primary' : ''} title="Check the mapping and use it for the next run. No data is converted." disabled={busy || !value.trim() || Boolean(sourceHandle && !sampleState)} onClick={() => void action('check')}><Check aria-hidden="true" />{operation==='check' ? 'Validating...' : 'Validate mapping'}</button>
      {columns && <button className="primary" title="Check rules and columns, then convert up to five rows to Beacon individuals." disabled={busy || !value.trim() || needsDictionary || !sampleState} onClick={()=>void action('test')}>
        <Eye aria-hidden="true"/>{operation==='test'?'Previewing...':'Preview conversion'}</button>}
      <button className="mapping-save" title="Save a copy of the mapping" disabled={busy || !value.trim()} onClick={() => void action('save')}><Save aria-hidden="true" />Save as...</button>
      </div>
    </div>
    {!value && !columns && <p className="muted">Choose a mapping file in Conversion or write one in YAML. Edits never overwrite your original.</p>}
    {problem && <div className="mapping-error" role="alert"><pre>{problem}</pre>{line && <button onClick={() => { if (editor.current) { setView('yaml'); const at = editor.current.state.doc.line(line).from; editor.current.dispatch({selection: {anchor: at}, scrollIntoView: true}); editor.current.focus() } }}>Go to line {line}</button>}</div>}
    {notice && <p className="mapping-notice" role="status">{notice}</p>}
    {sampleState?.error && <p className="preview-notice">{sampleState.error}</p>}
    {columns && value.trim() && <div className="sample-bar">
      {operation==='test' ? <span role="status">Converting up to 5 rows to Beacon individuals...</span>
        : needsDictionary ? 'Select the REDCap dictionary in Conversion to preview the conversion.'
        : result ? <><strong>{sampleSummary(result)}</strong><span>{result.audit?.totalDecisions || 0} terminology decisions · {reviewCount(result)} need review</span>
          <button onClick={()=>setReview({})}><Eye/>View results</button></>
        : tested ? 'The draft or input changed. Preview again to refresh the results.'
        : 'Validation checks rules and column names. The preview also converts up to 5 rows to Beacon individuals.'}
    </div>}
    {review && result && <MappingResults result={result} field={review.field} onClose={()=>setReview(undefined)} onColumn={showColumn} onInspect={inspectTerm} suspended={suspended}/>}
    {columns && <div className="mapping-tab-panel column-workspace" role="region" id={`${tabId}-columns-panel`} aria-label="Columns" hidden={view !== 'columns'}>
      {view === 'columns' && (sample && tabular
        ? <ColumnMapper sample={sample} source={source} initialField={currentField} value={value} onChange={editVisual}
            beaconVersion={typeof sampleOptions?.output_version === 'string' ? sampleOptions.output_version : undefined}
            onSelect={setSelectedField} onDetails={()=>{setFocusColumn(true);setView('visual')}} onYaml={() => setView('yaml')} disabled={busy}
            result={result} onResults={field=>setReview({field})}/>
        : !sampleState && <p>Reading input columns...</p>)}
    </div>}
    <div className="mapping-tab-panel" role="tabpanel" id={`${tabId}-visual-panel`} aria-labelledby={`${tabId}-visual-tab`} hidden={view !== 'visual'}>
      {view === 'visual' && <MappingDiagram value={value} disabled={busy} sample={sample} initialField={focusColumn ? currentField : undefined}
        onField={columns ? setSelectedField : undefined} onSearch={onSearch} onChange={editVisual} onYaml={() => setView('yaml')}
        preview={result} onPreview={columns && !needsDictionary && sampleState ? ()=>void action('test',true) : undefined}/>}
    </div>
    <div className="mapping-tab-panel" role="tabpanel" id={`${tabId}-yaml-panel`} aria-labelledby={`${tabId}-yaml-tab`} hidden={view !== 'yaml'}><div className="mapping-yaml-tools"><button aria-label="Find in YAML" title="Find in YAML (Ctrl/Cmd+F)" onClick={() => { if (editor.current) openSearchPanel(editor.current) }}><Search aria-hidden="true" /></button></div><div ref={host} className="mapping-code-editor" /></div>
  </section>
}
