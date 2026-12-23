import { act, fireEvent, render, screen } from '@testing-library/react'
import { useState } from 'react'
import { beforeEach, it, expect, vi } from 'vitest'
import { EditorView } from '@codemirror/view'
import MappingEditor, { errorLine } from './MappingEditor'
import {post} from '../api'

vi.mock('../api', () => ({post:vi.fn()}))
beforeEach(()=>{ vi.mocked(post).mockReset() })

it('matches rows with returned individuals only by their engine index and invalidates a stale preview', async()=>{
  const props={value:'mappingVersion: 2\nbeacon:\n  individuals:\n    sex: {sourceField: sex}\n',
    dirty:false,source:'csv',sourceHandle:'uploaded',preview:{kind:'csv',text:'id,sex\n001,\n002,F\n',truncated:false},
    onChange:vi.fn(),onSave:vi.fn(),onValidate:vi.fn().mockResolvedValue(vi.fn())}
  const {rerender}=render(<MappingEditor {...props}/>)
  await screen.findByRole('button',{name:'Inspect column sex'})
  fireEvent.click(screen.getByRole('button',{name:'Advanced editor'}))
  vi.mocked(post).mockResolvedValueOnce({inputRows:2,warnings:[],individuals:[{id:'002',sex:{label:'Female',id:'NCIT:C16576'}}],
    rowPreviews:[
      {row:1,checks:[],omissions:[{source:'sex',target:'individuals',skipped:1,note:'Required value missing'}]},
      {row:2,individualIndex:0,omissions:[],checks:[{kind:'terminology',status:'assigned',source:'sex',target:'sex',
        reason:'direct_mapping',example:{input:'F',output:'NCIT:C16576',outputNote:'Female'}}]},
    ]})
  fireEvent.click(screen.getByRole('button',{name:'Preview'}))
  expect(await screen.findByText('No individual written')).toBeVisible()
  expect(post).toHaveBeenCalledWith('/api/mappings/preview',expect.objectContaining({reportExamples:true}))
  expect(screen.queryByText('Female')).toBeNull()
  fireEvent.click(screen.getByRole('button',{name:'Next input row'}))
  expect(screen.getByText('Individual 002')).toBeVisible()
  expect(screen.getByText('NCIT:C16576',{selector:'.preview-route small'})).toBeVisible()
  fireEvent.change(screen.getByLabelText('Show checks'),{target:{value:'field'}})
  expect(screen.queryByText('NCIT:C16576',{selector:'.preview-route small'})).toBeNull()
  rerender(<MappingEditor {...props} value={props.value+'# edit\n'}/>)
  expect(screen.queryByText('Individual 002')).toBeNull()
})

it('starts with columns and only applies a draft after validation and a successful sample', async () => {
  const apply = vi.fn()
  const check = vi.fn().mockRejectedValueOnce(new Error('Missing input column')).mockResolvedValue(apply)
  const value = 'mappingVersion: 2\nbeacon:\n  individuals:\n    sex: {sourceField: sex}\n'
  render(<MappingEditor value={value} dirty source="csv" sourceHandle="uploaded"
    preview={{kind:'csv',text:'id,sex\n001,F\n',truncated:false}}
    onChange={vi.fn()} onSave={vi.fn()} onValidate={check}/>)
  expect(await screen.findByRole('button',{name:'Inspect column sex'})).toBeVisible()
  expect(screen.queryByRole('tab',{name:'YAML'})).toBeNull()
  fireEvent.click(screen.getByRole('button',{name:'Advanced editor'}))
  fireEvent.click(screen.getByRole('tab',{name:'YAML'}))
  expect(screen.getByRole('textbox',{name:'Mapping editor'})).toHaveTextContent('sourceField: sex')
  fireEvent.click(screen.getByRole('button',{name:'Back to columns'}))
  const test = screen.getByRole('button',{name:'Preview conversion'})
  fireEvent.click(test)
  expect(await screen.findByRole('alert')).toHaveTextContent('Missing input column')
  expect(check).toHaveBeenCalledWith(value,['id','sex'])
  expect(post).not.toHaveBeenCalled()
  vi.mocked(post).mockRejectedValueOnce(new Error('Sample failed'))
  fireEvent.click(test)
  expect(await screen.findByRole('alert')).toHaveTextContent('Sample failed')
  expect(apply).not.toHaveBeenCalled()
  vi.mocked(post).mockResolvedValueOnce({inputRows:1,individuals:[{}],warnings:[],audit:{
    totalDecisions:1, counts:{keep:1}, rows:[{source_field:'sex', source_value:'F',
      converted_term_label:'Female', converted_term_id:'NCIT:C16576', review_action:'keep'}]
  }})
  fireEvent.click(test)
  await screen.findByRole('dialog')
  expect(apply).toHaveBeenCalledTimes(1)
  fireEvent.click(screen.getByRole('button',{name:'sex'}))
  expect(screen.getByLabelText('Sample conversion')).toHaveTextContent('Female NCIT:C16576')
})

it('renders YAML with line numbers, edits and sends exact text for validation and save', async () => {
  const onChange=vi.fn(), onValidate=vi.fn().mockResolvedValue(vi.fn()), onSave=vi.fn().mockResolvedValue('/synthetic/reviewed.yaml')
  const props={value:'mappingVersion: 2\n',dirty:false,onChange,onValidate,onSave}
  const {rerender}=render(<MappingEditor {...props}/>)
  expect(document.querySelector('.cm-lineNumbers')).toBeInTheDocument()
  const editor=EditorView.findFromDOM(screen.getByRole('textbox', {name:'Mapping editor'}))!
  act(() => editor.dispatch({changes:{from:0,to:editor.state.doc.length,insert:'mappingVersion: 2\n# reviewed\n'}}))
  expect(onChange).toHaveBeenCalledWith('mappingVersion: 2\n# reviewed\n')
  rerender(<MappingEditor {...props} value={'mappingVersion: 2\n# reviewed\n'} dirty/>)
  fireEvent.click(screen.getByRole('button',{name:'Validate mapping'}))
  expect(await screen.findByRole('status')).toHaveTextContent('Mapping is valid')
  expect(onSave).not.toHaveBeenCalled()
  expect(onValidate).toHaveBeenCalledWith('mappingVersion: 2\n# reviewed\n')
  fireEvent.click(screen.getByRole('button',{name:'Save as...'}))
  expect(await screen.findByText(/Saved to/)).toHaveTextContent('reviewed.yaml')
  expect(onSave).toHaveBeenCalledWith('mappingVersion: 2\n# reviewed\n')
})
it('shows engine diagnostics and navigates to a reported YAML line', async () => {
  render(<MappingEditor value={'mappingVersion: 2\ninvalid: [\n'} dirty onChange={vi.fn()} onSave={vi.fn()} onValidate={vi.fn().mockRejectedValue(new Error('YAML parse error at line 2, column 10'))}/>)
  fireEvent.click(screen.getByRole('button',{name:'Validate mapping'}))
  expect(await screen.findByRole('alert')).toHaveTextContent('YAML parse error')
  fireEvent.click(screen.getByRole('button',{name:'Go to line 2'}))
  const editor=EditorView.findFromDOM(screen.getByRole('textbox', {name:'Mapping editor'}))!
  expect(editor.state.doc.lineAt(editor.state.selection.main.head).number).toBe(2)
  expect(errorLine('Schema validation failed: /beacon/individuals')).toBeUndefined()
})

it('shares undo and redo across visual edits and YAML, without saving', () => {
  const original = 'mappingVersion: 2\n# Keep comment\nbeacon:\n  individuals:\n    sex: {sourceField: sex}\n'
  const onSave = vi.fn()
  function Harness() {
    const [value, setValue] = useState(original)
    return <MappingEditor value={value} dirty onChange={setValue} onSave={onSave} onValidate={vi.fn()} />
  }
  render(<Harness />)
  expect(screen.getByRole('button', {name:'Undo mapping edit'})).toBeDisabled()
  fireEvent.click(screen.getByRole('tab', {name:'Visual editor'}))
  fireEvent.change(screen.getByLabelText('beacon.individuals.sex.sourceField'), {target:{value:'reported_sex'}})
  expect(screen.getByRole('button', {name:'Undo mapping edit'})).toBeEnabled()
  fireEvent.click(screen.getByRole('tab', {name:'YAML editor'}))
  const editor = EditorView.findFromDOM(screen.getByRole('textbox', {name:'Mapping editor'}))!
  expect(editor.state.doc.toString()).toContain('reported_sex')
  fireEvent.click(screen.getByRole('button', {name:'Undo mapping edit'}))
  expect(editor.state.doc.toString()).toBe(original)
  fireEvent.click(screen.getByRole('button', {name:'Redo mapping edit'}))
  expect(editor.state.doc.toString()).toContain('reported_sex')
  fireEvent.click(screen.getByRole('tab', {name:'Visual editor'}))
  expect(screen.getByLabelText('beacon.individuals.sex.sourceField')).toHaveValue('reported_sex')
  expect(onSave).not.toHaveBeenCalled()
})

it('clears mapping undo history when a different document is loaded', () => {
  const props = {value:'mappingVersion: 2\n', dirty:false, onChange:vi.fn(), onSave:vi.fn(), onValidate:vi.fn()}
  const {rerender} = render(<MappingEditor {...props} />)
  const editor = EditorView.findFromDOM(screen.getByRole('textbox', {name:'Mapping editor'}))!
  act(() => editor.dispatch({changes:{from:editor.state.doc.length,insert:'# edit\n'}}))
  expect(screen.getByRole('button', {name:'Undo mapping edit'})).toBeEnabled()
  rerender(<MappingEditor {...props} value={'mappingVersion: 2\nproject: {id: another}\n'} />)
  expect(screen.getByRole('button', {name:'Undo mapping edit'})).toBeDisabled()
})

it('offers two accessible editors for the same mapping and keyboard navigation', () => {
  render(<MappingEditor value={'mappingVersion: 2\nbeacon:\n  individuals:\n    sex: {sourceField: sex}\n'} dirty={false} onChange={vi.fn()} onSave={vi.fn()} onValidate={vi.fn()} />)
  expect(screen.getAllByRole('tab')).toHaveLength(2)
  expect(screen.getByRole('tab', { name: 'YAML editor' })).toHaveAttribute('aria-selected', 'true')
  fireEvent.click(screen.getByRole('tab', { name: 'Visual editor' }))
  expect(screen.getByRole('tabpanel', { name: 'Visual editor' })).toBeVisible()
  expect(screen.getByLabelText('beacon.individuals.sex.sourceField')).toHaveValue('sex')
  fireEvent.keyDown(screen.getByRole('tab', { name: 'Visual editor' }), { key: 'ArrowRight' })
  expect(screen.getByRole('tab', { name: 'YAML editor' })).toHaveFocus()
  expect(screen.getByRole('tabpanel', { name: 'YAML editor' })).toBeVisible()
  expect(screen.getByRole('textbox', { name: 'Mapping editor' })).toHaveTextContent('sourceField: sex')
})
