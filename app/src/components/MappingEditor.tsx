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
import { Check, Save, Search, GitBranch, Braces, Undo2, Redo2 } from 'lucide-react'
import MappingDiagram from './MappingDiagram'

export function errorLine(message: string): number | undefined {
  const found = message.match(/\bline\s*:\s*(\d+)|\bline\s+(\d+)\s*,?\s+column/i)
  const line = Number(found?.[1] || found?.[2])
  return line > 0 ? line : undefined
}
export default function MappingEditor({ value, filename, dirty, onChange, onValidate, onSave }: {
  value: string; filename?: string; dirty: boolean; onChange: (value: string) => void
  onValidate: (value: string) => Promise<void>; onSave: (value: string) => Promise<string | null>
}) {
  const host = useRef<HTMLDivElement>(null)
  const editor = useRef<EditorView>(null)
  const change = useRef(onChange); change.current = onChange
  const editable = useRef(new Compartment())
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState('')
  const [notice, setNotice] = useState('')
  const [line, setLine] = useState<number>()
  const [view, setView] = useState<'yaml' | 'visual'>('yaml')
  const [history, setHistory] = useState({ undo: 0, redo: 0 })
  const tabId = useId()
  const views = [
    { id: 'visual', label: 'Visual editor', Icon: GitBranch },
    { id: 'yaml', label: 'YAML editor', Icon: Braces },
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
    if (previous === text) return
    // Both editors use CodeMirror's history. Only the changed range is replaced,
    // so visual edits preserve unrelated text and YAML cursor positions.
    let start = 0, end = previous.length, nextEnd = text.length
    while (start < end && start < nextEnd && previous[start] === text[start]) start++
    while (end > start && nextEnd > start && previous[end - 1] === text[nextEnd - 1]) { end--; nextEnd-- }
    cm.dispatch({changes: {from: start, to: end, insert: text.slice(start, nextEnd)}, annotations: isolateHistory.of('full')})
  }
  async function action(validate: boolean) {
    if (busy) return
    setBusy(true); setProblem(''); setNotice(''); setLine(undefined)
    editor.current?.dispatch(setDiagnostics(editor.current.state, []))
    try {
      if (validate) { await onValidate(value); setNotice('Mapping is valid. These edits will be used for the next conversion. No file was saved.') }
      else { const saved = await onSave(value); if (saved) setNotice(`Saved to ${saved}. ${dirty ? 'Validate the edited mapping before running.' : ''}`) }
    } catch (reason) {
      const message = (reason as Error).message
      setProblem(message)
      const at = errorLine(message)
      if (editor.current && at && at <= editor.current.state.doc.lines) {
        setLine(at)
        const location = editor.current.state.doc.line(at)
        editor.current.dispatch(setDiagnostics(editor.current.state, [{from: location.from, to: location.to, severity: 'error', message}]))
      }
    } finally { setBusy(false) }
  }
  return <section className="mapping-pane">
    <div className="pane-heading"><h1>Mapping file</h1><span className="read-only-label">{dirty ? 'Unvalidated edits' : 'Selected mapping'}</span></div>
    <p>{filename || 'Load a mapping in Conversion, or start with a synthetic example.'} Edits never overwrite the original.</p>
    <div className="mapping-toolbar">
      <div className="mapping-document-actions">
      <button className="primary" disabled={busy || !value.trim()} onClick={() => void action(true)}><Check aria-hidden="true" />{busy ? 'Working...' : 'Validate mapping'}</button>
      <button className="mapping-save" disabled={busy || !value.trim()} onClick={() => void action(false)}><Save aria-hidden="true" />Save as...</button>
      </div>
      <div className="mapping-history-actions" role="group" aria-label="Mapping edit history">
      <button aria-label="Undo mapping edit" title="Undo mapping edit" disabled={busy || !history.undo} onClick={() => { if (editor.current) undo(editor.current) }}><Undo2 aria-hidden="true" /></button>
      <button aria-label="Redo mapping edit" title="Redo mapping edit" disabled={busy || !history.redo} onClick={() => { if (editor.current) redo(editor.current) }}><Redo2 aria-hidden="true" /></button>
      </div>
    </div>
    {problem && <div className="mapping-error" role="alert"><strong>Mapping could not be validated or saved</strong><pre>{problem}</pre>{line && <button onClick={() => { if (editor.current) { const at = editor.current.state.doc.line(line).from; editor.current.dispatch({selection: {anchor: at}, scrollIntoView: true}); editor.current.focus() } }}>Go to line {line}</button>}</div>}
    {notice && <p role="status">{notice}</p>}
    <p className="mapping-view-note">One mapping, two editors. Select a rule in the visual editor to edit its fields. Use YAML for settings not available there.</p>
    <div className="mapping-tabs" role="tablist" aria-label="Mapping views">
      {views.map(({id, label, Icon}, index) => <button key={id} role="tab" id={`${tabId}-${id}-tab`} aria-controls={`${tabId}-${id}-panel`} aria-selected={view === id} tabIndex={view === id ? 0 : -1} onClick={() => setView(id)} onKeyDown={event => {
        const next = event.key === 'ArrowRight' ? (index + 1) % views.length : event.key === 'ArrowLeft' ? (index + views.length - 1) % views.length : event.key === 'Home' ? 0 : event.key === 'End' ? views.length - 1 : -1
        if (next < 0) return
        event.preventDefault(); setView(views[next].id)
        document.getElementById(`${tabId}-${views[next].id}-tab`)?.focus()
      }}><Icon aria-hidden="true" />{label}</button>)}
    </div>
    <div className="mapping-tab-panel" role="tabpanel" id={`${tabId}-visual-panel`} aria-labelledby={`${tabId}-visual-tab`} hidden={view !== 'visual'}>{view === 'visual' && <MappingDiagram value={value} disabled={busy} onChange={editVisual} onYaml={() => setView('yaml')} />}</div>
    <div className="mapping-tab-panel" role="tabpanel" id={`${tabId}-yaml-panel`} aria-labelledby={`${tabId}-yaml-tab`} hidden={view !== 'yaml'}><div className="mapping-yaml-tools"><button aria-label="Find in YAML" title="Find in YAML (Ctrl/Cmd+F)" onClick={() => { if (editor.current) openSearchPanel(editor.current) }}><Search aria-hidden="true" /></button></div><div ref={host} className="mapping-code-editor" /></div>
    <p className="muted">{view === 'yaml' && 'YAML · two-space indentation · Ctrl/Cmd+F to find · Ctrl/Cmd+Z to undo. '}Validation uses the Convert-Pheno engine.</p>
  </section>
}
