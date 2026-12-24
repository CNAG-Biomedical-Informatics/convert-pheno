import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import App from './App'
import { version } from '../package.json'
import registry from '../../share/schema/public-conversions.json'
import * as api from './api'
import { selectPaths, confirmAction, revealRun, installOhdsi, downloadOhdsi, cancelOhdsiDownload, chooseResourceDirectory, projectFile, finishQuit, mappingDigest } from './desktop'
import { checkForUpdates, installUpdate, cancelUpdate, openExternal } from './desktop'
import { readSettings } from './settings'
import type { Conversion, Job, OptionDefinition } from './types'
import { writeText } from '@tauri-apps/plugin-clipboard-manager'
import {starterMapping} from './mappingEdits'
import {parse} from 'yaml'

// Multi-view workflows can exceed Vitest's 5s default on hosted Intel Macs.
const workflowTest = { timeout: 15_000 }

const native = vi.hoisted(() => ({ theme: vi.fn(), title: vi.fn(), listener: undefined as undefined | ((event: { payload: string }) => void) }))
vi.mock('@tauri-apps/api/core', () => ({ isTauri: () => true }))
vi.mock('@tauri-apps/plugin-clipboard-manager', () => ({ writeText: vi.fn() }))
vi.mock('@tauri-apps/api/window', () => ({ getCurrentWindow: () => ({ setTheme: native.theme, setTitle: native.title }) }))
vi.mock('@tauri-apps/api/event', () => ({ listen: vi.fn(async (_name, callback) => { native.listener = callback; return () => {} }) }))
vi.mock('./api', () => ({ getConversions: vi.fn(), getReportExamples: vi.fn(), listJobs: vi.fn(), submitJob: vi.fn(), getExample: vi.fn(), inputPreview: vi.fn(), outputPreview: vi.fn(), cancelJob: vi.fn(), deleteJob: vi.fn(), deleteJobFiles: vi.fn(), deleteAllJobs: vi.fn(), cancelPendingJobs: vi.fn(), getResources: vi.fn(), getJobSettings: vi.fn(), updateJobSettings: vi.fn(), post: vi.fn(), uploadFiles: vi.fn(), downloadOutput: vi.fn() }))
vi.mock('./desktop', () => ({
  checkForUpdates: vi.fn(), installUpdate: vi.fn(), cancelUpdate: vi.fn(),
  mappingDigest: vi.fn(), projectFile: vi.fn(), finishQuit: vi.fn(), selectPaths: vi.fn(), openExternal: vi.fn(), revealRun: vi.fn(), confirmAction: vi.fn(), saveMappingCopy: vi.fn(), installOhdsi: vi.fn(), downloadOhdsi: vi.fn(), cancelOhdsiDownload: vi.fn(), chooseResourceDirectory: vi.fn(), resourceDirectory: vi.fn(async () => '/synthetic/resources'), connection: vi.fn(async () => ({ outputRoot: '/synthetic/app/runs' })),
}))

const pxf: Conversion = {
  id: 'pxf2bff', label: 'Phenopacket v2 to Beacon v2', available: true,
  source: { id: 'pxf', label: 'Phenopacket v2', kind: 'json', inputShape: 'Phenopacket' },
  target: { id: 'beacon', label: 'Beacon v2', kind: 'json' }, resources: [],
  input: { transports: ['json', 'multipart'], files: [{ name: 'source', label: 'Phenopacket document', required: true, multiple: false, accept: ['.json'] }] },
  entities: { default: ['individuals'], supported: ['individuals', 'biosamples'] }, options: [],
}
const csv: Conversion = {
  ...pxf, id: 'csv2bff', label: 'CSV to Beacon v2', source: { id: 'csv', label: 'CSV', kind: 'table', inputShape: 'Rows' },
  input: { transports: ['multipart'], files: [
    { name: 'source', label: 'CSV data', required: true, multiple: false, accept: ['.csv'] },
    { name: 'mapping', label: 'Mapping file', required: true, multiple: false, accept: ['.yaml'] },
  ] }, options: [{ name: 'separator', label: 'Column separator', kind: 'string', default: ',' }],
}
const example = { phenopacket: { id: 'synthetic-1' } }
const auditOption: OptionDefinition = { name: 'term_audit', label: 'Terminology audit', kind: 'string', default: 'none', values: ['none', 'tsv', 'xlsx'] }
const completed: Job = { id: 'run1', conversion: 'pxf2bff', created: 1, status: 'completed', sources: [], options: {}, output: {},
  result: { artifacts: [{ id: 'individuals', filename: 'individuals.json', kind: 'json', mediaType: 'application/json', bytes: 2 }], warnings: ['Synthetic warning'], meta: {} },
}
async function start() { render(<App />); await screen.findByLabelText('Conversion formats') }
async function loadExample() {
  fireEvent.click(screen.getByRole('button', { name: 'Load example' }))
  await screen.findByRole('button', { name: 'Preview input' })
  expect(screen.getByRole('button', {name:'Conversion',current:'page'})).toBeVisible()
}
async function previewExample() {
  await loadExample()
  fireEvent.click(screen.getByRole('button', { name: 'Preview input' }))
  await screen.findByRole('heading', { name: 'Input preview' })
}
function menu(id: string) { act(() => native.listener?.({ payload: id })) }

async function reviewExample(digest='original') {
  const text = starterMapping('csv','synthetic','id','Sex')
  const row = {source_field:'Sex', source_value:'F', source_label:'F', lookup_query:'F', lookup_column:'label', row:1, ontology:'ncit'}
  const term = {id:'C16576',label:'Female',curie:'NCIT:C16576'}
  const job = (revised:boolean):Job=>({
    ...completed, conversion:csv.id, id:revised?'reviewed':'original', created:revised?2:1, sources:['input.csv','map.yaml'],
    fingerprints:[{role:'source',filename:'input.csv',sha256:'same'},{role:'mapping',filename:'map.yaml',sha256:revised?'new':'original'}],
    ...(revised?{reviewOf:'original'}:{}),
    options:{term_audit:'xlsx',separator:','}, output:{entities:['individuals']},
    result:{artifacts:[{id:'term-audit',filename:'audit.xlsx',kind:'xlsx',mediaType:'sheet',bytes:100}], warnings:[], meta:{terminologyAudit:{
      totalDecisions:1, previewRows:1, previewLimitPerAction:100, truncated:false,reportArtifactId:'term-audit',settings:{},
      rows:revised?[{...row,review_action:'keep',converted_term_label:term.label,converted_term_id:term.curie,lookup_resolution:'direct_term'}]
        :[{...row,review_action:'resolve_or_accept_fallback',decision_reason:'no_candidate'}],
      counts:{keep:revised?1:0,resolve_or_accept_fallback:revised?0:1},
    }}},
  })
  const jobs:Job[] = []
  vi.mocked(api.getConversions).mockResolvedValue([{...csv,options:[...csv.options,auditOption]}])
  vi.mocked(api.getResources).mockResolvedValue([{id:'ncit',installed:true,bundled:true,contentVersion:'test'}])
  vi.mocked(api.getExample).mockResolvedValue({transport:'multipart',files:[
    {role:'source',filename:'input.csv',content:btoa('id,Sex\n01,F\n')},
    {role:'mapping',filename:'map.yaml',content:btoa(text)},
  ]})
  vi.mocked(api.uploadFiles).mockImplementation(async ([file])=>[{id:file.name,filename:file.name,directory:false,bytes:file.size}])
  vi.mocked(api.listJobs).mockImplementation(async ()=>[...jobs])
  vi.mocked(api.submitJob).mockImplementation(async ()=>{
    const result = job(jobs.length>0)
    jobs.push(result)
    return result
  })
  vi.mocked(api.inputPreview).mockResolvedValue({kind:'csv',text:'id,Sex\n01,F\n',truncated:false})
  vi.mocked(mappingDigest).mockResolvedValue(digest)
  vi.mocked(api.post).mockImplementation(async (path:string)=>(path==='/api/ontology/search'
    ? {database:'ncit',truncated:false,rows:[term]}
    : {id:'checked',filename:'checked.yaml',bytes:200,directory:false}) as never)
  await start(); await loadExample(); menu('run')
  fireEvent.click(await screen.findByRole('button',{name:'Terminology Review'}))
  await waitFor(()=>expect(mappingDigest).toHaveBeenCalledWith(text))
  fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
}

async function assignTerm() {
  fireEvent.click(await screen.findByRole('button',{name:'Search & edit mapping'}))
  await waitFor(()=>expect(screen.getByRole('button',{name:'Search'})).toBeEnabled())
  fireEvent.click(screen.getByRole('button',{name:'Search'}))
  fireEvent.click(await screen.findByRole('button',{name:'Save term'}))
  fireEvent.click(screen.getByRole('button',{name:'Apply to draft'}))
}

describe('native desktop workspace', () => {
  beforeEach(() => {
    vi.clearAllMocks(); localStorage.clear()
    vi.mocked(api.post).mockReset()
    vi.mocked(api.uploadFiles).mockReset()
    vi.mocked(api.inputPreview).mockReset()
    vi.mocked(mappingDigest).mockReset()
    vi.stubGlobal('matchMedia', vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })))
    native.theme.mockResolvedValue(undefined)
    native.title.mockResolvedValue(undefined)
    vi.mocked(writeText).mockResolvedValue(undefined)
    vi.mocked(api.getConversions).mockResolvedValue([pxf, csv])
    vi.mocked(api.listJobs).mockResolvedValue([])
    vi.mocked(api.getResources).mockResolvedValue([])
    vi.mocked(api.getJobSettings).mockResolvedValue({ maxConcurrentJobs: 1, maxAllowedConcurrentJobs: 16 })
    vi.mocked(api.getExample).mockResolvedValue(example)
    vi.mocked(api.submitJob).mockResolvedValue(completed)
    vi.mocked(api.outputPreview).mockResolvedValue({ text: '[]', data: [], truncated: false })
    vi.mocked(selectPaths).mockResolvedValue([])
    vi.mocked(confirmAction).mockResolvedValue(true)
    vi.mocked(projectFile).mockResolvedValue(null)
    vi.mocked(finishQuit).mockResolvedValue(undefined)
    vi.mocked(checkForUpdates).mockResolvedValue({ latest: '1.1.0', available: true, installable: true })
    vi.mocked(openExternal).mockResolvedValue(undefined)
  })
  it('links to documentation and the source repository', async () => {
    await start()
    expect(screen.getByRole('link', { name: 'Documentation' })).toHaveAttribute('href', 'https://cnag-biomedical-informatics.github.io/convert-pheno/')
    expect(screen.getByRole('link', { name: 'GitHub' })).toHaveAttribute('href', 'https://github.com/CNAG-Biomedical-Informatics/convert-pheno')
  })
  it('opens About from the native menu without losing the conversion', async () => {
    await start(); await loadExample(); menu('about')
    const dialog = screen.getByRole('dialog', { name: 'About Convert-Pheno' })
    expect(within(dialog).getByAltText('')).toHaveAttribute('src', '/convert-pheno-mark.svg')
    expect(within(dialog).getByText(`Desktop version ${version}`)).toBeVisible()
    expect(dialog).toHaveTextContent('Third-party components retain their own licenses.')
    fireEvent.click(within(dialog).getByRole('button', { name: 'Close About Convert-Pheno' }))
    expect(dialog).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Preview input' })).toBeVisible()
  })
  it('checks for updates manually by default and remembers an explicit startup preference', async () => {
    await start()
    expect(checkForUpdates).not.toHaveBeenCalled()
    menu('settings')
    fireEvent.click(await screen.findByText('Desktop updates'))
    const preference = screen.getByRole('checkbox', {name:'Check for updates at startup'})
    expect(preference).not.toBeChecked()
    fireEvent.click(preference)
    expect(readSettings().checkUpdates).toBe(true)
    expect(checkForUpdates).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', {name:'Check now'}))
    expect(await screen.findByRole('button', {name:'Install and restart'})).toBeEnabled()
    fireEvent.click(screen.getByRole('button', {name:'Later'}))
    expect(installUpdate).not.toHaveBeenCalled()
  })
  it('only notifies at startup and installs only the version explicitly accepted', async () => {
    localStorage.setItem('convert-pheno.desktop.settings', JSON.stringify({checkUpdates:true}))
    let rejectDownload!: (reason: string) => void
    let report!: Parameters<typeof installUpdate>[1]
    vi.mocked(installUpdate).mockImplementationOnce((_version, progress) => {
      report = progress
      return new Promise((_, reject) => { rejectDownload = reject })
    })
    vi.mocked(cancelUpdate).mockImplementationOnce(async () => rejectDownload('Update cancelled.'))
    await start()
    const notice = await screen.findByRole('button', {name:'Desktop 1.1.0 available'})
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    expect(installUpdate).not.toHaveBeenCalled()
    fireEvent.click(notice)
    fireEvent.click(screen.getByRole('button', {name:'Install and restart'}))
    expect(installUpdate).toHaveBeenCalledWith('1.1.0', expect.any(Function))
    expect(screen.getByText('Starting download…')).toBeVisible()
    expect(screen.queryByRole('button', {name:'Cancel download'})).not.toBeInTheDocument()
    act(() => report({completedBytes: 128, totalBytes: 1024}))
    expect(screen.getByRole('progressbar', {name:'Update download'})).toHaveAttribute('value','128')
    menu('quit')
    expect(finishQuit).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', {name:'Cancel download'}))
    expect(await screen.findByRole('alert')).toHaveTextContent('Update cancelled.')
    act(() => report({completedBytes: 512, totalBytes: 1024}))
    expect(screen.queryByRole('progressbar')).not.toBeInTheDocument()
    vi.mocked(installUpdate).mockImplementationOnce(async (_version, progress) => progress('installing'))
    fireEvent.click(screen.getByRole('button', {name:'Install and restart'}))
    expect(await screen.findByText('Installing the update and restarting…')).toBeVisible()
    expect(within(screen.getByRole('dialog')).queryByRole('button')).not.toBeInTheDocument()
    expect(installUpdate).toHaveBeenCalledTimes(2)
    expect(checkForUpdates).toHaveBeenCalledTimes(1)
  })
  it('does not interrupt unsaved project edits with an update', async () => {
    await start(); await loadExample(); menu('updates')
    expect(await screen.findByRole('button', {name:'Install and restart'})).toBeDisabled()
    expect(screen.getByText(/Save or close your project/)).toBeVisible()
    fireEvent.click(screen.getByRole('button', {name:'Later'}))
    expect(screen.getByRole('button', {name:'Preview input'})).toBeVisible()
    expect(installUpdate).not.toHaveBeenCalled()
  })
  it.each(['queued','running','cancelling'] as const)('blocks updates while a job is %s', async status => {
    vi.mocked(api.listJobs).mockResolvedValue([{...completed, status}])
    await start(); menu('updates')
    expect(await screen.findByRole('button', {name:'Install and restart'})).toBeDisabled()
    expect(screen.getByText(/Wait for all conversions/)).toBeVisible()
  })
  it('reports manual check failures and offers GitHub for a build without a signing key', async () => {
    vi.mocked(checkForUpdates).mockRejectedValueOnce('Cannot reach GitHub.')
      .mockResolvedValueOnce({latest:'1.1.0', available:true, installable:false})
    await start(); menu('updates')
    expect(await screen.findByRole('alert')).toHaveTextContent('Cannot reach GitHub.')
    fireEvent.click(screen.getByRole('button', {name:'Try again'}))
    expect(await screen.findByText(/Use the installer/)).toBeVisible()
    expect(screen.queryByRole('button', {name:'Install and restart'})).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', {name:'GitHub Releases'}))
    expect(openExternal).toHaveBeenCalledWith('https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases/latest')
  })
  it('shows the saved project name and unsaved marker only in the native title', async () => {
    await start(); await previewExample()
    expect(native.title).toHaveBeenLastCalledWith('Convert-Pheno')
    expect(screen.queryByRole('heading', {name:/Untitled project/})).not.toBeInTheDocument()
    vi.mocked(projectFile).mockResolvedValue({file:{id:'project1',filename:'Study A.cpheno'}})
    menu('save')
    await waitFor(()=>expect(native.title).toHaveBeenLastCalledWith('Study A - Convert-Pheno'))
    expect(within(screen.getByRole('banner')).queryByText(/Study A/)).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button',{name:'Edit JSON'}))
    fireEvent.change(screen.getByLabelText('JSON input'),{target:{value:'[{"id":"changed"}]'}})
    await waitFor(()=>expect(native.title).toHaveBeenLastCalledWith('Study A * - Convert-Pheno'))
    expect(within(screen.getByRole('banner')).queryByText(/Study A/)).not.toBeInTheDocument()
    expect(within(screen.getByLabelText('Workspace explorer')).queryByText(/Study A/)).not.toBeInTheDocument()
    menu('save')
    await waitFor(()=>expect(native.title).toHaveBeenLastCalledWith('Study A - Convert-Pheno'))
    expect(within(screen.getByRole('banner')).queryByText(/Study A/)).not.toBeInTheDocument()
  })
  it.each(['new', 'open', 'close-project', 'quit', 'reload'])('protects unsaved example data on %s', async (action) => {
    await start(); await previewExample(); menu(action)
    const prompt = screen.getByRole('dialog')
    expect(within(prompt).getByText(/unsaved changes/)).toBeInTheDocument()
    fireEvent.click(within(prompt).getByRole('button', { name: 'Cancel' }))
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    expect(projectFile).not.toHaveBeenCalled()
    expect(finishQuit).not.toHaveBeenCalled()
    expect(screen.getByRole('heading', { name: 'Input preview' })).toBeInTheDocument()
  })
  it('saves pasted data before closing a project and keeps global run history', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([completed])
    vi.mocked(projectFile).mockResolvedValue({file: {id:'project1',filename:'example.cpheno'}})
    await start(); await loadExample(); menu('close-project')
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', {name:'Save'}))
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument())
    expect(projectFile).toHaveBeenCalledWith('save', expect.objectContaining({jsonInput: JSON.stringify(example, null, 2)}), undefined)
    expect(native.title).toHaveBeenLastCalledWith('Convert-Pheno')
    expect(screen.getByRole('button', {name:/^pxf2bff completed/})).toBeInTheDocument()
  })
  it('keeps the current project when the save dialog is cancelled or saving fails', async () => {
    await start(); await previewExample(); menu('new')
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', {name:'Save'}))
    await waitFor(() => expect(projectFile).toHaveBeenCalledTimes(1))
    expect(screen.getByRole('dialog')).toBeInTheDocument()
    vi.mocked(projectFile).mockRejectedValueOnce(new Error('Disk full'))
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', {name:'Save'}))
    expect(await within(screen.getByRole('dialog')).findByRole('alert')).toHaveTextContent('Disk full')
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', {name:'Cancel'}))
    expect(screen.getByRole('heading', {name:'Input preview'})).toBeInTheDocument()
  })
  it('starts a new conversion from the sidebar without losing prior runs', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([completed])
    await start(); await previewExample()
    const newConversion = screen.getByRole('button', {name:'New conversion'})
    fireEvent.click(newConversion)
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', {name:'Cancel'}))
    expect(screen.getByRole('heading', {name:'Input preview'})).toBeVisible()
    fireEvent.click(newConversion)
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', {name:'Discard'}))
    expect(await screen.findByRole('button', {name:'Conversion', current:'page'})).toBeVisible()
    expect(screen.getByRole('button', {name:/^pxf2bff completed/})).toBeVisible()
  })
  it('discards edits only after confirmation and completes an approved quit', async () => {
    await start(); await loadExample(); menu('new')
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', {name:'Discard'}))
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument())
    expect(projectFile).not.toHaveBeenCalled()
    expect(native.title).toHaveBeenLastCalledWith('Convert-Pheno')
    menu('quit')
    await waitFor(() => expect(finishQuit).toHaveBeenCalledOnce())
  })
  it('does not stop active runs when opening a project and asks separately before quitting', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([{...completed,status:'running'}])
    await start(); menu('new')
    expect(api.cancelJob).not.toHaveBeenCalled()
    expect(screen.getByRole('button', {name:/^pxf2bff running/})).toBeInTheDocument()
    vi.mocked(confirmAction).mockResolvedValueOnce(false)
    menu('quit')
    await waitFor(() => expect(confirmAction).toHaveBeenCalledWith('Quit with active conversions?', expect.any(String)))
    expect(finishQuit).not.toHaveBeenCalled()
    expect(api.cancelJob).not.toHaveBeenCalled()
  })
  it('restores project data, prompts for missing sources and saves to the same project', async () => {
    vi.mocked(projectFile).mockResolvedValueOnce({file:{id:'project1',filename:'example.cpheno'},
      settings:{conversion:'csv2bff',options:{separator:';'},output:{entities:['individuals']}}, files:{},
      mapping:'mappingVersion: 2\n', mappingDirty:true, runs:['older-run'],
      missing:[{role:'source',path:'missing.csv',directory:false}]})
    await start(); menu('open')
    await screen.findByRole('button', {name:'Locate missing file'})
    expect(screen.getByLabelText('Source format')).toHaveValue('csv')
    menu('run')
    expect(await screen.findByRole('alert')).toHaveTextContent('Locate the missing project files')
    vi.mocked(selectPaths).mockResolvedValueOnce([{id:'found',filename:'missing.csv',bytes:10,directory:false}])
    fireEvent.click(screen.getByRole('button', {name:'Locate missing file'}))
    await waitFor(() => expect(screen.queryByRole('button', {name:'Locate missing file'})).not.toBeInTheDocument())
    vi.mocked(projectFile).mockResolvedValueOnce({file:{id:'project2',filename:'example.cpheno'}})
    menu('save')
    await waitFor(() => expect(projectFile).toHaveBeenLastCalledWith('save', expect.objectContaining({mapping:'mappingVersion: 2\n', mappingDirty:true, files:{source:['found']},runs:['older-run']}), 'project1'))
    await waitFor(() => expect(native.title).toHaveBeenLastCalledWith('example - Convert-Pheno'))
  })
  it('shows the toolbar route once using source and target badges', async () => {
    await start()
    expect(screen.getByRole('button', {name:'Conversion'})).toHaveAttribute('aria-current', 'page')
    const badges = screen.getByLabelText('Conversion formats')
    expect(within(badges).getByText(pxf.source.label)).toBeInTheDocument()
    expect(within(badges).getByText(pxf.target.label)).toBeInTheDocument()
    expect(screen.queryByText(pxf.label)).not.toBeInTheDocument()

    fireEvent.change(screen.getByLabelText('Source format'), { target: { value: 'csv' } })
    expect(within(badges).getByText(csv.source.label)).toBeInTheDocument()
    expect(within(badges).getByText(csv.target.label)).toBeInTheDocument()
    expect(within(badges).queryByText(pxf.source.label)).not.toBeInTheDocument()
    expect(screen.queryByText(csv.label)).not.toBeInTheDocument()
  })
  it('loads examples only when requested', async () => {
    await start(); expect(api.getExample).not.toHaveBeenCalled()
    await previewExample()
    expect(screen.queryByLabelText('JSON input')).not.toBeInTheDocument()
    expect(screen.getByText(/You do not need to paste anything/)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Edit JSON' }))
    expect(screen.getByLabelText('JSON input')).toHaveValue(JSON.stringify(example, null, 2))
  })
  it.each(['pcornet', 'sentinel', 'i2b2'])('loads a file example for %s even when JSON input is accepted', async (source) => {
    vi.mocked(api.getConversions).mockResolvedValue([{...pxf, id:`${source}2bff`, source:{...pxf.source,id:source,label:source}}])
    vi.mocked(api.getExample).mockResolvedValue({transport:'multipart',files:[{role:'source',filename:`${source}.zip`,content:btoa('synthetic package')}]})
    vi.mocked(api.uploadFiles).mockResolvedValue([{id:'example-file',filename:`${source}.zip`,directory:false,bytes:17}])
    await start()
    await loadExample()
    expect(api.getExample).toHaveBeenCalledWith(source)
    expect(api.uploadFiles).toHaveBeenCalledOnce()
    expect(screen.getByRole('button', {name:'Run conversion'})).toBeEnabled()
    expect(api.inputPreview).not.toHaveBeenCalled()
  })
  it('clears stale success banners when loading another example and identifies the loaded format', async () => {
    await start(); await loadExample()
    expect(screen.getByRole('status')).toHaveTextContent('Phenopacket v2 example loaded.')
    expect(screen.queryByRole('button',{name:'Replace with example'})).not.toBeInTheDocument()
    vi.mocked(selectPaths).mockResolvedValue([{id:'file',filename:'new.json',directory:false,bytes:5}])
    fireEvent.click(screen.getByRole('button',{name:'Browse...'}))
    await screen.findByText('new.json',{selector:'.file-selection small'})
    let resolveExample!: (value: unknown) => void
    vi.mocked(api.getExample).mockReturnValueOnce(new Promise((resolve) => { resolveExample = resolve }))
    fireEvent.click(screen.getByRole('button', {name: 'Replace with example'}))
    expect(screen.queryByText(/example loaded/)).not.toBeInTheDocument()
    await act(async () => resolveExample(example))
    expect(screen.getByRole('status')).toHaveTextContent('Phenopacket v2 example loaded.')
    fireEvent.change(screen.getByLabelText('Source format'), {target: {value: 'csv'}})
    expect(screen.queryByText(/example loaded/)).not.toBeInTheDocument()
  })
  it('submits a job using the catalog output defaults', async () => {
    await start(); await loadExample()
    fireEvent.click(screen.getByRole('button', { name: 'Run conversion' }))
    await screen.findByRole('button', { name: /individuals.json/ })
    expect(api.submitJob).toHaveBeenCalledWith({ conversion: 'pxf2bff', input: { data: example }, options: {}, output: { entities: ['individuals'] } })
  })
  it('does not show a blank JSON editor unless explicitly requested', async () => {
    await start()
    fireEvent.click(screen.getByRole('button', { name: 'Input' }))
    expect(screen.queryByLabelText('JSON input')).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Paste JSON instead' }))
    expect(screen.getByLabelText('JSON input')).toHaveAccessibleDescription(expect.stringContaining('not an API request'))
  })
  it('forwards a disabled provenance option as a boolean', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([{...pxf, options: [
      {name: 'source_info', label: 'Include source provenance', kind: 'boolean', default: true},
    ]}])
    await start(); await loadExample()
    fireEvent.click(screen.getByLabelText('Include source provenance'))
    fireEvent.click(screen.getByRole('button', {name: 'Run conversion'}))
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({options: {source_info: false}})))
  })
  it('opens the two-stage report without replacing the clinical preview', workflowTest, async () => {
    const route: Conversion = {
      ...pxf, id:'openehr2omop', label:'openEHR to OMOP',
      source:{...pxf.source,id:'openehr',label:'openEHR'}, target:{id:'omop',label:'OMOP',kind:'csv'},
      entities:{default:[],supported:[]},
      options:[{name:'conversion_report', label:'Conversion report',kind:'boolean',default:false}],
    }
    vi.mocked(api.getConversions).mockResolvedValue([route,
      {...pxf,id:'openehr2bff',label:'openEHR to Beacon',source:route.source},
      {...pxf,id:'bff2omop',label:'Beacon to OMOP',source:{...pxf.target,inputShape:'Individuals'},target:route.target}])
    const reportJob: Job = {...completed,conversion:route.id,result:{
      artifacts:[
        {id:'conversion-report',filename:'conversion-report.json',kind:'json',mediaType:'application/json',bytes:400},
        {id:'PERSON',filename:'PERSON.csv',kind:'csv',mediaType:'text/csv',bytes:120},
        {id:'term-audit',filename:'term-audit.xlsx',kind:'xlsx',mediaType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',bytes:100},
      ], warnings:[], meta:{
        hasReportExamples:true,
        reportDetails:{bff2omop:{0:{decisions:[1],conceptId:8507},1:{decisions:[0],conceptId:0}}},
        terminologyAudit:{totalDecisions:4, previewRows:2, previewLimitPerAction:1, truncated:true,
          reportArtifactId:'term-audit', settings:{}, counts:{keep:1, resolve_or_accept_fallback:3},
          rows:[
            {source_value:'example:23', source_label:'Sample condition', converted_term_id:'OHDSI:NA0000', review_action:'resolve_or_accept_fallback'},
            {source_value:'NCIT:C20197', source_label:'Male', converted_term_id:'SNOMED:8507', review_action:'keep'},
          ]},
        conversionReport:{schemaVersion:1,conversion:route.id,stages:[
        {stage:'openehr2bff', records:[{source:'COMPOSITION',target:'individuals',input:4,written:1,
          excluded:0,skipped:0,note:'Compositions grouped by patient'}], counts:{terminology:{derived_id:1}},
          checks:[{kind:'terminology',source:'OBSERVATION',target:'measures.assayCode',
            status:'derived_id',reason:'Local identifier built from source text',count:1}]},
        {stage:'bff2omop', resolution:{resolved:1,attempted:4},
          records:[{source:'phenotypicFeatures',target:'OBSERVATION',input:7,written:3,
          excluded:4,skipped:0}],counts:{terminology:{unresolved:3,resolved:1}}, checks:[
          {kind:'terminology',source:'sex',target:'PERSON.gender_concept_id',status:'resolved',reason:'identifier_standard',count:1},
          {kind:'terminology',source:'diseases.diseaseCode',target:'CONDITION_OCCURRENCE.condition_concept_id',
            status:'unresolved',reason:'no_standard_concept',count:3},
        ]},
      ]}},
    }}
    // A real history refresh still lists the submitted job while the report is open.
    vi.mocked(api.submitJob).mockImplementationOnce(async () => {
      vi.mocked(api.listJobs).mockResolvedValue([reportJob])
      return reportJob
    })
    vi.mocked(api.getReportExamples).mockResolvedValue({openehr2bff:{0:{input:'Original test',output:'openEHR:test'}}})
    await start()
    await loadExample()
    expect(screen.getByLabelText('Conversion report')).toBeChecked()
    expect(screen.getByLabelText('Keep field examples in Report')).toBeChecked()
    menu('run')
    await waitFor(()=>expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({options:{conversion_report:true},reportExamples:true})))
    await waitFor(()=>expect(api.outputPreview).toHaveBeenCalledWith('run1','PERSON'))
    const views = within(screen.getByRole('navigation',{name:'Workspace views'}))
    expect(views.getAllByRole('button').slice(-3).map(button => button.textContent))
      .toEqual(['Terminology Review', 'Report', 'Outputs'])
    expect(views.getByRole('button',{name:'Outputs',current:'page'})).toBeVisible()
    expect(api.getReportExamples).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button',{name:'Data flow'}))
    expect(screen.getByText('Internal target')).toBeVisible()
    expect(screen.getByText('Clinical compositions')).toBeVisible()
    expect(screen.getByText('One object per person')).toBeVisible()
    expect(screen.getByText('3 unmatched lookups')).toBeVisible()
    fireEvent.click(screen.getAllByRole('button',{name:'View report'})[1])
    expect(screen.getByRole('button',{name:'Report',current:'page'})).toBeVisible()
    fireEvent.click(screen.getByRole('button',{name:'Outputs'}))
    expect(screen.getByRole('button',{name:/PERSON.csv/})).toBeVisible()
    expect(screen.getByText('conversion-report.json')).not.toBeVisible()
    expect(screen.getByText('term-audit.xlsx')).not.toBeVisible()
    fireEvent.click(screen.getByText('Reports (2)'))
    fireEvent.click(screen.getByRole('button',{name:/conversion-report.json/}))
    expect(screen.getByRole('button',{name:'Report',current:'page'})).toBeVisible()
    const first = within(screen.getByRole('region',{name:'1. openEHR to Beacon'}))
    const last = within(screen.getByRole('region',{name:'2. Beacon to OMOP'}))
    expect(first.getByRole('heading')).toHaveAccessibleName(/openEHR 4 compositions to Beacon.* 1 individual/)
    expect(last.getByRole('heading')).toHaveAccessibleName(/Beacon.* to OMOP/)
    expect(last.getByRole('button',{name:'Terminology'})).toHaveAccessibleDescription('Review 1 of 4 lookups matched Check unmatched terms')
    expect(last.getByRole('button',{name:'Records'})).toHaveAccessibleDescription('Info 4 excluded by mapping rules')
    expect(last.getByText('4 excluded by mapping rules')).toBeVisible()
    fireEvent.click(last.getByRole('button',{name:'Records'}))
    expect(screen.getByRole('table',{name:'Record counts'})).toHaveTextContent('phenotypicFeatures')
    fireEvent.click(last.getByRole('button',{name:'Terminology'}))
    expect(screen.getByText('1 of 4').parentElement).toHaveTextContent('term occurrences resolved (25%)')
    fireEvent.click(screen.getByRole('button',{name:'Unresolved 3'}))
    expect(screen.getByText('No eligible standard concept')).toBeVisible()
    expect(screen.queryByText('Exact standard concept')).not.toBeInTheDocument()
    expect(last.getByText('Sample condition')).toBeVisible()
    expect(last.getByText('One example from 3 occurrences')).toBeVisible()
    expect(last.getByText('0', {selector:'.report-value strong'})).toBeVisible()
    const review = () => last.getByRole('button',{name:/Review CONDITION_OCCURRENCE/})
    fireEvent.click(review())
    const audit = within(screen.getByRole('region',{name:'Terminology review'}))
    expect(audit.getByText(/Preview: 1 of 3 decisions/)).toBeVisible()
    expect(audit.getByText('example:23')).toBeVisible()
    expect(audit.queryByText('NCIT:C20197')).not.toBeInTheDocument()
    fireEvent.click(audit.getByRole('button',{name:'Back to report'}))
    expect(last.getByRole('button',{name:'Unresolved 3'})).toHaveAttribute('aria-pressed','true')
    fireEvent.click(last.getByRole('button',{name:'Resolved 1'}))
    expect(last.getByText('8507')).toBeVisible()
    fireEvent.click(last.getByRole('button',{name:/Review PERSON.gender/}))
    expect(screen.getByRole('table',{name:'Terminology review decisions'})).toHaveTextContent('NCIT:C20197')
    fireEvent.click(screen.getByRole('button',{name:'Show all terms'}))
    const all = screen.getByRole('table',{name:'Terminology review decisions'})
    expect(all).toHaveTextContent('NCIT:C20197')
    expect(all).toHaveTextContent('example:23')
    fireEvent.click(screen.getByRole('button',{name:'Back to report'}))
    fireEvent.click(first.getByRole('button',{name:'Records'}))
    expect(screen.getByText('Compositions grouped by patient')).toBeVisible()
    fireEvent.click(first.getByRole('button',{name:'Terminology'}))
    expect(screen.getByText(/No OHDSI lookup/)).toBeVisible()
    expect(screen.getByRole('button',{name:'Local ID 1'})).toBeVisible()
    expect(await first.findByText('Original test')).toBeVisible()
    expect(first.getByText('openEHR:test')).toBeVisible()
    fireEvent.click(first.getByLabelText('Show one example per row'))
    expect(first.queryByText('Original test')).not.toBeInTheDocument()
    expect(api.getReportExamples).toHaveBeenCalledTimes(2)
    fireEvent.click(screen.getByRole('button',{name:'Save JSON...'}))
    expect(api.downloadOutput).toHaveBeenCalledWith('run1','conversion-report','conversion-report.json')
    fireEvent.click(within(screen.getByRole('navigation',{name:'Workspace views'})).getByRole('button',{name:'Conversion'}))
    fireEvent.click(screen.getByLabelText('Conversion report'))
    vi.mocked(api.submitJob).mockResolvedValueOnce({...completed,id:'run2',conversion:route.id})
    menu('run')
    await waitFor(()=>expect(api.submitJob).toHaveBeenLastCalledWith(expect.objectContaining({options:{conversion_report:false}})))
    expect(vi.mocked(api.submitJob).mock.calls.at(-1)?.[0]).not.toHaveProperty('reportExamples')
  })
  it('does not transfer field example consent from the bundled example to selected files or future runs', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([{...pxf,options:[
      {name:'conversion_report', label:'Conversion report',kind:'boolean',default:false},
    ]}])
    await start()
    const option = () => screen.getByLabelText('Keep field examples in Report')
    expect(option()).not.toBeChecked()
    await loadExample()
    expect(option()).toBeChecked()
    vi.mocked(selectPaths).mockResolvedValue([{id:'replacement',filename:'selected.json',directory:false,bytes:2}])
    fireEvent.click(screen.getByRole('button',{name:'Browse...'}))
    await screen.findByText('selected.json',{selector:'.file-selection small'})
    expect(option()).not.toBeChecked()
    fireEvent.click(option())
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({reportExamples:true})))
    fireEvent.click(screen.getByRole('button',{name:'Conversion'}))
    expect(option()).not.toBeChecked()
  })
  it('enables auditing for a synthetic JSON example but lets the user disable it', async () => {
    vi.mocked(api.submitJob).mockResolvedValueOnce(completed).mockResolvedValueOnce({...completed,id:'run2'})
    vi.mocked(api.getConversions).mockResolvedValue([{ ...pxf, options: [auditOption] }])
    await start()
    expect(screen.getByLabelText('Create terminology audit (adds processing time)')).not.toBeChecked()
    await loadExample()
    expect(screen.getByLabelText('Create terminology audit (adds processing time)')).toBeChecked()
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({ options: { term_audit: 'xlsx' } })))
    fireEvent.click(within(screen.getByRole('navigation', {name:'Workspace views'})).getByRole('button', {name:'Conversion'}))
    fireEvent.click(screen.getByLabelText('Create terminology audit (adds processing time)'))
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenLastCalledWith(expect.objectContaining({ options: { term_audit: 'none' } })))
  })
  it('does not silently audit a file that replaces the example', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([{...pxf, options:[auditOption]}])
    await start(); await loadExample()
    vi.mocked(selectPaths).mockResolvedValue([{id:'file',filename:'new.json',directory:false,bytes:5}])
    fireEvent.click(screen.getByRole('button', {name:'Browse...'}))
    await screen.findByText('new.json', {selector:'.file-selection small'})
    expect(screen.getByLabelText('Create terminology audit (adds processing time)')).not.toBeChecked()
  })
  it('enables the audit without overriding multipart example options and saves that choice', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([{...csv, options:[...csv.options, auditOption]}])
    vi.mocked(api.getExample).mockResolvedValue({transport:'multipart',options:{separator:';'},files:[
      {role:'source',filename:'example.csv',content:btoa('id;sex\n1;F\n')},
      {role:'mapping',filename:'mapping.yaml',content:btoa('mappingVersion: 2\n')},
    ]})
    vi.mocked(api.uploadFiles).mockResolvedValueOnce([{id:'data',filename:'example.csv',directory:false,bytes:11}])
      .mockResolvedValueOnce([{id:'map',filename:'mapping.yaml',directory:false,bytes:18}])
    await start()
    await loadExample()
    expect(screen.getByRole('button',{name:'Edit mapping'})).toBeVisible()
    expect(screen.getByLabelText('Create terminology audit (adds processing time)')).toBeChecked()
    menu('save')
    await waitFor(()=>expect(projectFile).toHaveBeenCalledWith('save',expect.objectContaining({
      settings:expect.objectContaining({options:{separator:';',term_audit:'xlsx'}}),
    }),undefined))
  })
  it('uses selected files rather than a previously loaded JSON example', async () => {
    await start(); await loadExample()
    vi.mocked(selectPaths).mockResolvedValue([{id: 'replacement', filename: 'selected.json', directory: false, bytes: 2}])
    fireEvent.click(screen.getByRole('button', { name: 'Browse...' }))
    await screen.findByText('selected.json', {selector: '.file-selection small'})
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({input: {files: {source: ['replacement']}}})))
  })
  it('does not invent a maturity badge', async () => {
    await start(); expect(document.querySelector('.maturity')).not.toBeInTheDocument()
  })
  it.each(['term-audit', 'term-audit-tsv'])('opens terminology review when selecting %s instead of a spreadsheet placeholder', async (id) => {
    const artifacts = [
      {id:'term-audit',filename:'term-audit.xlsx',kind:'xlsx' as const,mediaType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',bytes:100},
      {id:'term-audit-tsv',filename:'term-audit-tsv.tsv',kind:'tsv' as const,mediaType:'text/tab-separated-values',bytes:100},
    ]
    vi.mocked(api.submitJob).mockResolvedValue({
      ...completed,
      result: { artifacts, warnings: [], meta: { terminologyAudit: {
        totalDecisions: 0, previewRows: 0, previewLimitPerAction: 100, truncated: false,
        reportArtifactId: 'term-audit', settings: {}, rows: [],
        counts: { keep: 0, review_similarity: 0, resolve_or_accept_fallback: 0, review_source_fallback: 0 },
      } } },
    })
    await start(); await loadExample(); menu('run')
    await screen.findByText('term-audit.xlsx')
    fireEvent.click(screen.getByRole('button',{name: new RegExp(id === 'term-audit' ? 'term-audit.xlsx' : 'term-audit-tsv.tsv')}))
    expect(await screen.findByRole('heading',{name:'Terminology review'})).toBeInTheDocument()
    expect(api.outputPreview).not.toHaveBeenCalled()
    expect(screen.getByRole('button',{name:'Save Excel report...'})).toBeInTheDocument()
  })
  it('shows maturity supplied by the registry', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([{ ...pxf, maturity: 'experimental' }])
    await start(); expect(screen.getByText('Conversion: experimental')).toBeInTheDocument()
  })
  it('reviews a value, undoes it, checks the real draft and compares the new job with the original', workflowTest, async () => {
    await reviewExample()
    await assignTerm()
    expect(api.submitJob).toHaveBeenCalledTimes(1)
    fireEvent.click(screen.getByRole('button',{name:'Undo Sex = F'}))
    expect(screen.queryByRole('button',{name:'Check & rerun'})).toBeNull()
    await assignTerm()
    vi.mocked(api.post).mockRejectedValueOnce(new Error('Invalid mapping field'))
    fireEvent.click(screen.getByRole('button',{name:'Check & rerun'}))
    expect(await screen.findByRole('alert')).toHaveTextContent('Invalid mapping field')
    expect(api.submitJob).toHaveBeenCalledTimes(1)
    fireEvent.click(screen.getByRole('button',{name:'Check & rerun'}))
    const compare = await screen.findByRole('button',{name:'Compare with original run'})
    const [url,body] = vi.mocked(api.post).mock.calls.at(-1)!
    expect(url).toBe('/api/mappings')
    expect(body).toMatchObject({profile:'csv',headers:['id','Sex']})
    expect(parse((body as {text:string}).text).beacon.individuals.sex.terms).toEqual({F:{id:'NCIT:C16576',label:'Female'}})
    expect(api.submitJob).toHaveBeenLastCalledWith({
      conversion:csv.id, reviewOf:'original', input:{files:{source:['input.csv'],mapping:['checked']}},
      output:{entities:['individuals']},options:{separator:',',term_audit:'xlsx'},
    })
    fireEvent.click(compare)
    expect(screen.getByLabelText('Comparison run')).toHaveValue('original')
    expect(screen.getByRole('row',{name:/Decisions to review/})).toHaveTextContent('-1')
    expect(screen.getByText('Female · NCIT:C16576')).toBeVisible()
  })
  it('restores the original file when undoing the last correction after Validate mapping', workflowTest, async () => {
    await reviewExample()
    await assignTerm()
    fireEvent.click(screen.getByRole('button',{name:'Sex'}))
    const check = await screen.findByRole('button',{name:'Validate mapping'})
    await waitFor(()=>expect(check).toBeEnabled())
    fireEvent.click(check)
    await screen.findByText(/Mapping is valid/)
    fireEvent.click(screen.getByRole('button',{name:'Back to review'}))
    fireEvent.click(screen.getByRole('button',{name:'Undo Sex = F'}))
    expect(screen.queryByRole('button',{name:'Check & rerun'})).toBeNull()
    menu('run')
    await waitFor(()=>expect(api.submitJob).toHaveBeenCalledTimes(2))
    expect(api.submitJob).toHaveBeenLastCalledWith(expect.objectContaining({
      input:{files:{source:['input.csv'],mapping:['map.yaml']}},
    }))
  })
  it('keeps the audit read-only if the draft and run have different mapping digests',async()=>{
    await reviewExample('changed')
    expect(screen.getByRole('button',{name:'Search ncit.db'})).toBeVisible()
    expect(screen.queryByRole('button',{name:'Search & edit mapping'})).toBeNull()
  })
  it('never applies a review to a different project, even with the same route',async()=>{
    await reviewExample()
    await assignTerm()
    menu('new')
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button',{name:'Discard'}))
    fireEvent.click(await screen.findByRole('button',{name:/^csv2bff completed/}))
    fireEvent.click(screen.getByRole('button',{name:'Terminology Review'}))
    fireEvent.click(screen.getByRole('button',{name:'Evidence'}))
    expect(screen.queryByRole('button',{name:'Check & rerun'})).toBeNull()
    expect(screen.queryByRole('button',{name:'Search & edit mapping'})).toBeNull()
  })
  it('rejects malformed JSON without starting a job', async () => {
    await start(); await previewExample()
    fireEvent.click(screen.getByRole('button', { name: 'Edit JSON' }))
    fireEvent.change(screen.getByLabelText('JSON input'), { target: { value: '{bad' } })
    menu('run')
    await screen.findByRole('alert'); expect(api.submitJob).not.toHaveBeenCalled()
  })
  it('requires the input files declared by the registry', async () => {
    await start()
    const button = screen.getByRole('button', { name: 'Run conversion' })
    expect(button).toBeDisabled()
    expect(button).toHaveAccessibleDescription(expect.stringContaining('Select Phenopacket document or load the example'))
    menu('run')
    expect(await screen.findByRole('alert')).toHaveTextContent('Select Phenopacket document')
    expect(api.submitJob).not.toHaveBeenCalled()
  })
  it('keeps JSON when changing only the output, including in the explorer', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([pxf, {...pxf, id:'pxf2csv', target:csv.source, entities:{supported:[], default:[]}}])
    await start(); await loadExample()
    expect(within(screen.getByLabelText('Workspace explorer')).getByText('Phenopacket v2 JSON')).toBeVisible()
    fireEvent.click(screen.getByLabelText('individuals'))
    expect(screen.getByRole('button',{name:'Run conversion'})).toBeDisabled()
    fireEvent.change(screen.getByLabelText('Target format'),{target:{value:'pxf2csv'}})
    expect(screen.getByText('JSON input loaded.')).toBeVisible()
    fireEvent.click(screen.getByRole('button',{name:'Run conversion'}))
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith({conversion:'pxf2csv', input:{data:example}, options:{}, output:{}}))
  })
  it('keeps compatible files and settings but drops inputs not supported by the new target', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([csv, {...csv,id:'csv2pxf', target:pxf.source,
      entities:{supported:[],default:[]},input:{...csv.input,files:[csv.input.files[0]]}}])
    vi.mocked(api.getExample).mockResolvedValue({transport:'multipart',options:{separator:';'},files:[
      {role:'source',filename:'a.csv',content:btoa('id\n1\n')},{role:'mapping',filename:'a.yaml',content:btoa('mappingVersion: 2')}]})
    vi.mocked(api.uploadFiles).mockResolvedValueOnce([{id:'source',filename:'a.csv',directory:false,bytes:5}])
      .mockResolvedValueOnce([{id:'map',filename:'a.yaml',directory:false,bytes:18}])
    await start()
    await loadExample()
    fireEvent.change(screen.getByLabelText('Target format'),{target:{value:'csv2pxf'}})
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith({conversion:'csv2pxf',input:{files:{source:['source']}},options:{separator:';'},output:{}}))
  })
  it('ignores a late example from a previous route', async () => {
    let finish!: (value: unknown) => void
    vi.mocked(api.getExample).mockReturnValueOnce(new Promise(resolve => {finish = resolve}))
    await start()
    fireEvent.click(screen.getByRole('button',{name:'Load example'}))
    fireEvent.change(screen.getByLabelText('Source format'),{target:{value:'csv'}})
    await act(async () => finish(example))
    expect(screen.queryByText(/example loaded/)).not.toBeInTheDocument()
    expect(screen.getByRole('button',{name:'Run conversion'})).toBeDisabled()
  })
  it('loads data and mapping together from Mapping without redirecting to another load prompt', async () => {
    vi.mocked(api.getExample).mockResolvedValue({transport:'multipart',files:[
      {role:'source',filename:'example.csv',content:btoa('id\n1\n')},
      {role:'mapping',filename:'mapping.yaml',content:btoa('mappingVersion: 2\n')},
    ]})
    vi.mocked(api.uploadFiles).mockResolvedValueOnce([{id:'data',filename:'example.csv',directory:false,bytes:5}])
      .mockResolvedValueOnce([{id:'map',filename:'mapping.yaml',directory:false,bytes:18}])
    await start()
    fireEvent.change(screen.getByLabelText('Source format'),{target:{value:'csv'}})
    fireEvent.click(screen.getByRole('button',{name:'Mapping'}))
    fireEvent.click(screen.getByRole('button',{name:'Load example'}))
    await waitFor(()=>expect(screen.getByRole('status')).toHaveTextContent('CSV example loaded. Mapping included.'))
    expect(screen.getByRole('button',{name:'Mapping'})).toHaveAttribute('aria-current','page')
    expect(api.uploadFiles).toHaveBeenCalledTimes(2)
    fireEvent.click(screen.getByRole('button', { name: 'Back to conversion' }))
    expect(screen.getByRole('button', { name: 'Run conversion' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button',{name:'Input'}))
    expect(screen.getByText(/Your input files are loaded/)).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Load example' })).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Back to conversion' }))
    expect(screen.queryByRole('button', { name: 'Replace with example' })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Run conversion' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Input' }))
    vi.mocked(api.inputPreview).mockResolvedValue({text:'id\n1\n',truncated:false})
    fireEvent.click(within(screen.getByRole('heading', { name: 'Input data' }).closest('section')!).getByRole('button', { name: 'example.csv' }))
    await screen.findByRole('heading', { name: 'example.csv' })
    fireEvent.click(screen.getByRole('button', { name: 'Back to conversion' }))
    expect(screen.getByRole('button', { name: 'Run conversion' })).toBeInTheDocument()
    expect(api.uploadFiles).toHaveBeenCalledTimes(2)
  })
  it('submits the optional mapping together with a loaded BFF JSON example', async () => {
    const route: Conversion = {...pxf, id:'bff2omop', source:{...pxf.source,id:'beacon',label:'Beacon v2'},
      target:{id:'omop',label:'OMOP-CDM',kind:'table'},
      input:{transports:['json','multipart'],files:[
        {name:'source',label:'BFF document',required:true,multiple:false,accept:['.json']},
        {name:'mapping',label:'Terminology mapping',required:false,multiple:false,accept:['.yaml']},
      ]}}
    vi.mocked(api.getConversions).mockResolvedValue([route])
    vi.mocked(api.getExample).mockResolvedValue([{id:'synthetic-1'}])
    vi.mocked(api.inputPreview).mockResolvedValue({text:'mappingVersion: 2',truncated:false})
    vi.mocked(api.uploadFiles).mockResolvedValue([{id:'json-handle',filename:'input.json',directory:false,bytes:20}])
    await start(); await loadExample()
    expect(api.getExample).toHaveBeenCalledWith('beacon')
    vi.mocked(selectPaths).mockResolvedValueOnce([{id:'map-handle',filename:'terms.yaml',directory:false,bytes:20}])
    fireEvent.click(screen.getAllByRole('button',{name:'Browse...'})[1])
    await screen.findByRole('heading',{name:'Mapping file'})
    fireEvent.click(screen.getByRole('button',{name:'Back to conversion'}))
    await screen.findByText('terms.yaml',{selector:'small'})
    fireEvent.click(screen.getByRole('button',{name:'Run conversion'}))
    await waitFor(()=>expect(api.submitJob).toHaveBeenCalled())
    expect(vi.mocked(api.submitJob).mock.calls[0][0]).toMatchObject({input:{files:{source:['json-handle'],mapping:['map-handle']}}})
  })
  it('sends opaque native file handles, not filesystem paths', async () => {
    await start(); fireEvent.change(screen.getByLabelText('Source format'), { target: { value: 'csv' } })
    vi.mocked(selectPaths).mockResolvedValueOnce([{ id: 'source-handle', filename: 'synthetic.csv', directory: false, bytes: 20 }])
    fireEvent.click(screen.getAllByRole('button', { name: 'Browse...' })[0])
    await screen.findByText('synthetic.csv', { selector: 'small' })
    vi.mocked(selectPaths).mockResolvedValueOnce([{ id: 'mapping-handle', filename: 'mapping.yaml', directory: false, bytes: 20 }])
    vi.mocked(api.inputPreview).mockResolvedValue({ text: 'mapping_version: 2', truncated: false })
    fireEvent.click(screen.getAllByRole('button', { name: 'Browse...' })[1])
    await screen.findByLabelText('Mapping editor')
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({ conversion: 'csv2bff', input: { files: { source: ['source-handle'], mapping: ['mapping-handle'] } }, options: { separator: ',' } })))
  })
  it('keeps completed runs when starting another conversion', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([completed])
    await start(); menu('new')
    const previous = screen.getByRole('button', {name:/^pxf2bff completed/})
    expect(previous).toHaveTextContent('Phenopacket v2')
    expect(previous).toHaveTextContent('Beacon v2')
  })
  it('shows the inferred Beacon input even when the report is off, without sending a default version', async () => {
    const route: Conversion = {
      ...pxf, id: 'bff2pxf', label: 'Beacon v2 to Phenopacket v2',
      source: {...pxf.source, id:'beacon', label:'Beacon v2', inputShape:'Individual'},
      target: {id:'pxf', label:'Phenopacket v2', kind:'json'},
      entities: {default:[], supported:[]},
      options: [{...registry.formats.beacon.input_version, name:'input_version', kind:'select'}],
    }
    const job: Job = {...completed, conversion:route.id,
      result:{...completed.result!, warnings:[], meta:{beaconInput:{inputVersion:'2.0.0', inputVersionSource:'measures'}}}}
    vi.mocked(api.getConversions).mockResolvedValue([route])
    vi.mocked(api.getExample).mockResolvedValue([{id:'synthetic-1', measures:[]}])
    vi.mocked(api.submitJob).mockImplementationOnce(async () => {
      vi.mocked(api.listJobs).mockResolvedValue([job])
      return job
    })
    await start()
    await loadExample()
    const input = screen.getByLabelText('Beacon input version')
    expect(input).toHaveDisplayValue('Auto-detect')
    fireEvent.change(input, {target:{value:'2.0.0'}})
    fireEvent.change(input, {target:{value:''}})
    menu('run')
    const summary = await screen.findByLabelText('Output summary')
    expect(summary).toHaveTextContent('Input: Beacon 2.0.0 (inferred from measures)')
    expect(summary).toHaveTextContent('No warnings recorded')
    expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({options:{}}))
  })
  it('submits the selected OMOP input and Beacon output versions independently', async () => {
    const omop: Conversion = {
      ...csv, id: 'omop2bff', label: 'OMOP to Beacon', source: { ...csv.source, id: 'omop', label: 'OMOP' },
      target: {...csv.target, defaultVersion:registry.formats.beacon.output_version.default},
      input: { transports: ['multipart'], files: [{ ...csv.input.files[0], label: 'OMOP tables', multiple: true }] },
      options: [
        { ...registry.formats.omop.input_version, name: 'input_version', kind: 'select', default: undefined },
        { ...registry.formats.beacon.output_version, name: 'output_version', kind: 'select', default: undefined },
      ],
    }
    vi.mocked(api.getConversions).mockResolvedValue([omop])
    await start()
    const input = screen.getByLabelText('OMOP input version')
    const output = screen.getByLabelText('Beacon output version')
    expect(input).toHaveDisplayValue('Auto-detect')
    expect(output).toHaveDisplayValue('2.3.0 (default)')
    expect(screen.getByLabelText('Review and convert')).toHaveTextContent('Beacon 2.3.0')
    fireEvent.change(input, { target: { value: '5.5' } })
    fireEvent.change(output, { target: { value: '2.0.0' } })
    expect(screen.getByLabelText('Review and convert')).toHaveTextContent('Beacon 2.0.0')
    vi.mocked(selectPaths).mockResolvedValueOnce([{ id: 'tables', filename: 'omop-tables', directory: true, bytes: 0 }])
    fireEvent.click(screen.getByRole('button', { name: 'Folder...' }))
    await screen.findByText('omop-tables', { selector: '.file-selection small' })
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({
      conversion: 'omop2bff', options: { input_version: '5.5', output_version: '2.0.0' },
    })))
  })
  it('shows the saved mapping version without overriding it, and catches conflicting selections', async () => {
    vi.mocked(api.getConversions).mockResolvedValue([{...csv,
      target:{...csv.target,defaultVersion:'2.3.0'},
      options:[{...registry.formats.beacon.output_version,name:'output_version',kind:'select',default:undefined}],
    }])
    vi.mocked(projectFile).mockResolvedValueOnce({file:{id:'saved',filename:'example.cpheno'},
      settings:{conversion:'csv2bff',options:{},output:{entities:['individuals']}},
      files:{mapping:[{id:'m',filename:'m.yaml'}],source:[{id:'s',filename:'s.csv'}]},
      mapping:starterMapping('csv','example','id','sex',undefined,'2.0.0'),runs:[],missing:[]})
    vi.mocked(api.submitJob).mockResolvedValue({...completed,conversion:'csv2bff',
      result:{...completed.result!,meta:{outputVersion:'2.0.0'}}})
    await start()
    menu('open')
    const select = screen.getByLabelText('Beacon output version')
    await waitFor(() => expect(select).toHaveDisplayValue('2.0.0 (mapping)'))
    fireEvent.change(select,{target:{value:'2.3.0'}})
    expect(screen.getByLabelText('Review and convert')).toHaveTextContent('Your mapping specifies 2.0.0')
    expect(screen.getByRole('button',{name:'Run conversion'})).toBeDisabled()
    fireEvent.change(select,{target:{value:''}})
    menu('run')
    expect(await screen.findByLabelText('Output summary')).toHaveTextContent('Beacon 2.0.0')
    expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({options:{}}))
  })
  it('sends a literal tab separator for OMOP table files', async () => {
    const omop: Conversion = { ...csv, id: 'omop2bff', label: 'OMOP to Beacon', source: { ...csv.source, id: 'omop', label: 'OMOP' },
      input: { transports: ['multipart'], files: [{ ...csv.input.files[0], label: 'OMOP tables', multiple: true }] },
      options: [{ name: 'separator', label: 'Column separator', kind: 'string' }] }
    vi.mocked(api.getConversions).mockResolvedValue([pxf, omop])
    await start()
    expect(screen.getByRole('checkbox', { name: 'biosamples' })).not.toHaveAccessibleDescription()
    fireEvent.change(screen.getByLabelText('Source format'), { target: { value: 'omop' } })
    expect(screen.getByRole('checkbox', { name: 'biosamples' })).toHaveAccessibleDescription(/requires SPECIMEN/)
    expect(screen.getByLabelText('Column separator')).toHaveValue('')
    fireEvent.change(screen.getByLabelText('Column separator'), { target: { value: '\t' } })
    vi.mocked(selectPaths).mockResolvedValue([{ id: 'tables', filename: 'omop-tables', directory: true, bytes: 0 }])
    fireEvent.click(screen.getByRole('button', { name: 'Folder...' }))
    await screen.findByText('omop-tables', { selector: '.file-selection small' })
    menu('run')
    await waitFor(() => expect(api.submitJob).toHaveBeenCalledWith(expect.objectContaining({ conversion: 'omop2bff', options: { separator: '\t' } })))
  })
  it('opens the first output automatically and shows warnings separately', async () => {
    await start(); await loadExample(); menu('run')
    await waitFor(() => expect(api.outputPreview).toHaveBeenCalledWith('run1', 'individuals'))
    expect(screen.getByLabelText('Output summary')).toHaveTextContent('1 output file')
    expect(within(screen.getByRole('navigation',{name:'Workspace views'})).getAllByRole('button').at(-1)).toHaveTextContent('Outputs')
    fireEvent.click(screen.getByRole('button', { name: 'Warnings (1)' }))
    expect(screen.getByText('Synthetic warning')).toBeInTheDocument()
  })
  it('keeps draft and historical run routes distinct and hides irrelevant tabs', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([completed])
    await start()
    const navigation = screen.getByRole('navigation', { name: 'Workspace views' })
    expect(within(navigation).queryByRole('button', { name: 'Mapping' })).not.toBeInTheDocument()
    expect(within(navigation).queryByRole('button', { name: 'Terminology Review' })).not.toBeInTheDocument()
    fireEvent.change(screen.getByLabelText('Source format'), { target: { value: 'csv' } })
    expect(within(navigation).getByRole('button', { name: 'Mapping' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: /^pxf2bff completed/ }))
    expect(within(screen.getByLabelText('Conversion formats')).getByText('Phenopacket v2')).toBeInTheDocument()
    expect(screen.getByText(/Run run1/)).toBeInTheDocument()
    fireEvent.click(within(navigation).getByRole('button', { name: 'Conversion' }))
    expect(within(screen.getByLabelText('Conversion formats')).getByText('CSV')).toBeInTheDocument()
    expect(within(screen.getByRole('region', { name: 'Review and convert' })).getByRole('button', { name: 'Run conversion' })).toBeInTheDocument()
  })
  it('updates the active run when swapping sides and opens the corresponding outputs', async () => {
    const second = {...completed,id:'run2',created:2}
    vi.mocked(api.listJobs).mockResolvedValue([completed,second])
    await start()
    fireEvent.click(screen.getByRole('button',{name:/^pxf2bff completed.*run2/}))
    const views = within(screen.getByRole('navigation',{name:'Workspace views'}))
    expect(views.getAllByRole('button').slice(-2).map(button => button.textContent))
      .toEqual(['Outputs', 'Compare'])
    fireEvent.click(screen.getByRole('button',{name:'Compare'}))
    expect(screen.getByLabelText('Comparison run')).toHaveValue('run1')
    fireEvent.click(screen.getByRole('button',{name:'Swap runs'}))
    expect(screen.getByLabelText('Selected run')).toHaveValue('run1')
    expect(screen.getByLabelText('Comparison run')).toHaveValue('run2')
    fireEvent.click(screen.getByRole('button',{name:'Outputs'}))
    await waitFor(() => expect(api.outputPreview).toHaveBeenCalledWith('run1','individuals'))
  })

  it('does not display a late preview from a previously selected run', async () => {
    const second = { ...completed, id: 'run2', conversion: 'csv2bff', created: 2 }
    vi.mocked(api.listJobs).mockResolvedValue([completed, second])
    let finishFirst!: (preview: {text: string; truncated: boolean}) => void
    vi.mocked(api.outputPreview).mockReturnValueOnce(new Promise((resolve) => { finishFirst = resolve }))
      .mockResolvedValueOnce({text: '[{"id":"second-output"}]', truncated: false})
    await start()
    fireEvent.click(screen.getByRole('button', { name: /^pxf2bff completed/ }))
    await waitFor(() => expect(api.outputPreview).toHaveBeenCalledWith('run1', 'individuals'))
    fireEvent.click(screen.getByRole('button', { name: /^csv2bff completed/ }))
    await screen.findByRole('button', { name: 'second-output' })
    await act(async () => finishFirst({text: '[{"id":"first-output"}]', truncated: false}))
    expect(screen.queryByRole('button', { name: 'first-output' })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'second-output' })).toBeInTheDocument()
    expect(api.outputPreview).toHaveBeenCalledTimes(2)
  })
  it('allows retrying a failed automatic preview without looping requests', async () => {
    vi.mocked(api.outputPreview).mockRejectedValueOnce(new Error('Output file is unavailable'))
      .mockResolvedValueOnce({ text: '[{"id":"recovered"}]', truncated: false })
    await start(); await loadExample(); menu('run')
    expect(await screen.findByRole('alert')).toHaveTextContent('Output file is unavailable')
    expect(api.outputPreview).toHaveBeenCalledTimes(1)
    fireEvent.click(screen.getByRole('button', { name: 'Retry preview' }))
    await screen.findByRole('button', { name: 'recovered' })
    expect(api.outputPreview).toHaveBeenCalledTimes(2)
  })
  it('displays an engine error without reporting success', async () => {
    vi.mocked(api.submitJob).mockRejectedValueOnce(new Error('Terminology database unavailable'))
    await start(); await loadExample(); menu('run')
    expect(await screen.findByRole('alert')).toHaveTextContent('Terminology database unavailable')
    expect(screen.queryByText('individuals.json')).not.toBeInTheDocument()
  })
  it('changes both application and native theme through Settings', async () => {
    await start(); menu('settings')
    await screen.findByText('One job at a time')
    const themes = within(screen.getByRole('group', {name: 'Theme'}))
    expect(themes.getByRole('radio', {name: 'System'})).toBeChecked()
    fireEvent.click(themes.getByRole('radio', {name: 'Dark'}))
    expect(document.documentElement.dataset.theme).toBe('dark')
    expect(native.theme).toHaveBeenLastCalledWith('dark')
    expect(screen.getByText('Dark theme · 3 of 3 panels enabled')).toBeVisible()
    fireEvent.click(themes.getByRole('radio', {name: 'Light'}))
    expect(native.theme).toHaveBeenLastCalledWith('light')
    fireEvent.click(themes.getByRole('radio', {name: 'System'}))
    expect(document.documentElement.dataset.theme).toBe('light')
    expect(native.theme).toHaveBeenLastCalledWith(null)
  })
  it('remembers independent workspace panels and returns to the previous view', async () => {
    await start(); await previewExample()
    fireEvent.click(screen.getByRole('button', {name: 'Settings'}))
    await screen.findByText('One job at a time')
    const panels = within(screen.getByRole('group', {name: 'Workspace panels'}))
    fireEvent.click(panels.getByRole('checkbox', {name: 'Workspace explorer'}))
    expect(screen.queryByRole('navigation', {name: 'Application'})).not.toBeInTheDocument()
    fireEvent.click(panels.getByRole('checkbox', {name: 'Record inspector'}))
    expect(panels.getByRole('checkbox', {name: 'Task panel'})).toBeChecked()
    expect(screen.getByText('System theme · 1 of 3 panels enabled')).toBeVisible()
    expect(JSON.parse(localStorage.getItem('convert-pheno.desktop.settings')!)).toEqual({
      theme: 'system', explorer: false, inspector: false, tasks: true, checkUpdates: false,
    })
    fireEvent.click(screen.getByRole('button', {name: 'Close Settings'}))
    expect(screen.getByRole('heading', {name: 'Input preview'})).toBeVisible()
    expect(screen.queryByLabelText('Record inspector')).not.toBeInTheDocument()
    menu('explorer')
    expect(screen.getByRole('navigation', {name: 'Application'})).toBeVisible()
  })
  it('shares the project output folder between Settings and Conversion', async () => {
    await start(); menu('settings')
    await screen.findByText('One job at a time')
    fireEvent.click(screen.getByText('Project output folder'))
    const folder = within(screen.getByRole('region', {name: 'Project output folder'}))
    vi.mocked(selectPaths).mockResolvedValueOnce([{ id: 'folder', filename: 'results', displayPath: '/project/results', directory: true, bytes: 0 }])
    fireEvent.click(folder.getByRole('button', {name: 'Choose folder...'}))
    expect(selectPaths).toHaveBeenCalledWith(true)
    const reset = await folder.findByRole('button', {name: 'Use default folder'})
    fireEvent.click(folder.getByRole('button', {name: 'Choose folder...'}))
    await waitFor(() => expect(selectPaths).toHaveBeenCalledTimes(2))
    expect(reset).toBeVisible()
    fireEvent.click(screen.getByRole('button', {name: 'Close Settings'}))
    expect(screen.getByText('/project/results')).toBeVisible()
    menu('settings')
    fireEvent.click(screen.getByText('Project output folder'))
    fireEvent.click(within(screen.getByRole('region', {name:'Project output folder'}))
      .getByRole('button', {name:'Use default folder'}))
    fireEvent.click(screen.getByRole('button', {name: 'Close Settings'}))
    expect(screen.getByText('/synthetic/app/runs')).toBeVisible()
    expect(selectPaths).toHaveBeenCalledTimes(2)
  })
  it('can reset a missing output folder without clearing missing inputs', async () => {
    vi.mocked(projectFile).mockResolvedValueOnce({file:{id:'project1', filename:'example.cpheno'},
      settings:{conversion:'pxf2bff', options:{}, output:{entities:['individuals']}}, files:{}, runs:[],
      missing:[{role:'source', path:'missing.json', directory:false}, {role:'destination', path:'/unavailable', directory:true}]})
    await start(); menu('open')
    await screen.findByText('/unavailable')
    menu('settings')
    fireEvent.click(await screen.findByText('Folder not found: /unavailable'))
    fireEvent.click(screen.getByRole('button', {name:'Use default folder'}))
    await screen.findByText('One job at a time')
    fireEvent.click(screen.getByRole('button', {name:'Close Settings'}))
    expect(screen.getByText('missing.json')).toBeVisible()
    expect(screen.queryByText('/unavailable')).not.toBeInTheDocument()
    expect(screen.getByRole('button', {name:'Locate missing file'})).toBeVisible()
  })
  it('keeps the OHDSI install visibly busy while the native checksum is running', async () => {
    const missing = {id:'ohdsi',installed:false,bundled:false,contentVersion:'2022',byteSize:3178364928}
    const installed = {...missing,installed:true}
    let finish!: (path: string) => void
    vi.mocked(api.getResources).mockResolvedValueOnce([missing]).mockResolvedValueOnce([installed])
    vi.mocked(installOhdsi).mockReturnValue(new Promise((resolve) => { finish = resolve }))
    await start()
    fireEvent.click(screen.getByRole('button',{name:'Resources'}))
    expect(await screen.findByText('3.0 GiB')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button',{name:'Install from file...'}))
    expect(screen.getByRole('button',{name:'Install from file...'})).toBeDisabled()
    expect(screen.getByText(/Verifying and installing the selected/)).toBeInTheDocument()
    await act(async () => finish('/synthetic/ohdsi.db'))
    expect(await screen.findByText('The verified OHDSI terminology database is installed.')).toBeInTheDocument()
    expect(screen.getByText('Installed')).toBeInTheDocument()
  })
  it('separates OHDSI installation from the bundled databases and flags unavailable ones', async () => {
    vi.mocked(api.getResources).mockResolvedValueOnce([
      {id:'ohdsi', installed:false, bundled:false, contentVersion:'2022'},
      {id:'ncit', installed:true, bundled:true, contentVersion:'2023'},
      {id:'hpo', installed:false, bundled:true, contentVersion:'2020'},
    ])
    await start()
    fireEvent.click(screen.getByRole('button', {name:'Resources'}))
    expect(await screen.findByText('Not installed')).toBeVisible()
    expect(screen.getByRole('button', {name:'Download and install'})).toBeVisible()
    expect(screen.getByText(/2 included with Convert-Pheno/)).toHaveTextContent('1 unavailable')
    expect(screen.getByText('NCIT')).not.toBeVisible()
    fireEvent.click(screen.getByText('Included terminology databases'))
    const table = within(screen.getByRole('table', {name:'Included databases'}))
    expect(table.getByText('NCIT')).toBeVisible()
    expect(table.getByText('HPO')).toBeVisible()
    expect(table.queryByText('OHDSI')).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', {name:'Close Terminology resources'}))
    expect(screen.getByLabelText('Source format')).toBeVisible()
  })
  it('shows the selected resource folder and refreshes installed resources', async () => {
    vi.mocked(chooseResourceDirectory).mockResolvedValue('/external/terminology')
    await start(); fireEvent.click(screen.getByRole('button',{name:'Resources'}))
    expect(await screen.findByText('/synthetic/resources')).toBeInTheDocument()
    fireEvent.click(screen.getByText('Resource folder'))
    fireEvent.click(screen.getByRole('button',{name:'Change folder...'}))
    expect(await screen.findByText('/external/terminology')).toBeInTheDocument()
    expect(await screen.findByText('Resource folder changed. Existing files were not moved.')).toBeInTheDocument()
  })
  it('downloads OHDSI with progress and refreshes availability after installation', async () => {
    const missing = {id:'ohdsi',installed:false,bundled:false,byteSize:100,contentVersion:'2022'}
    vi.mocked(api.getResources).mockResolvedValueOnce([missing]).mockResolvedValueOnce([{...missing,installed:true}])
    let finish!: (path: string) => void
    vi.mocked(downloadOhdsi).mockImplementation((report) => {
      report({completedBytes:50,totalBytes:100})
      return new Promise((resolve) => { finish = resolve })
    })
    await start(); fireEvent.click(screen.getByRole('button',{name:'Resources'}))
    fireEvent.click(await screen.findByRole('button',{name:'Download and install'}))
    expect(screen.getByRole('progressbar')).toHaveAttribute('value','50')
    expect(screen.getByRole('button',{name:'Install from file...'})).toBeDisabled()
    await act(async () => finish('/synthetic/ohdsi.db'))
    expect(await screen.findByText('The verified OHDSI terminology database is installed.')).toBeInTheDocument()
    expect(screen.getByRole('button',{name:'Download and reinstall'})).toBeEnabled()
  })
  it('cancels a download and allows retry after the native operation stops', async () => {
    let fail!: (error: Error) => void
    vi.mocked(downloadOhdsi).mockImplementation(() => new Promise((_, reject) => { fail = reject }))
    vi.mocked(cancelOhdsiDownload).mockResolvedValue(undefined)
    await start(); fireEvent.click(screen.getByRole('button',{name:'Resources'}))
    fireEvent.click(await screen.findByRole('button',{name:'Download and install'}))
    fireEvent.click(screen.getByRole('button',{name:'Cancel download'}))
    expect(cancelOhdsiDownload).toHaveBeenCalledOnce()
    await act(async () => fail(new Error('Download cancelled.')))
    expect(await screen.findByText('Download cancelled.')).toBeInTheDocument()
    expect(screen.getByRole('button',{name:'Download and install'})).toBeEnabled()
  })
  it('restores panels through native menu actions', async () => {
    await start(); menu('explorer')
    expect(screen.queryByLabelText('Workspace explorer')).not.toBeInTheDocument()
    menu('explorer'); expect(screen.getByLabelText('Workspace explorer')).toBeInTheDocument()
    menu('inspector'); expect(screen.queryByLabelText('Record inspector')).not.toBeInTheDocument()
  })
  it('resizes navigation using keyboard controls and resets without persisting width', async () => {
    await start()
    const divider = screen.getByRole('separator', { name: 'Resize left navigation' })
    fireEvent.keyDown(divider, { key: 'ArrowRight' })
    expect(screen.getByLabelText('Workspace explorer')).toHaveStyle({ width: '235px', flexBasis: '235px' })
    fireEvent.keyDown(divider, { key: 'End' })
    fireEvent.keyDown(divider, { key: 'ArrowRight' })
    expect(divider).toHaveAttribute('aria-valuenow', '350')
    fireEvent.keyDown(divider, { key: 'Home' })
    fireEvent.keyDown(divider, { key: 'ArrowLeft' })
    expect(divider).toHaveAttribute('aria-valuenow', '170')
    fireEvent.doubleClick(divider)
    expect(divider).toHaveAttribute('aria-valuenow', '225')
    expect(JSON.parse(localStorage.getItem('convert-pheno.desktop.settings')!)).toEqual({ theme: 'system', explorer: true, inspector: true, tasks: true, checkUpdates: false })
    menu('explorer')
    expect(screen.queryByRole('separator')).not.toBeInTheDocument()
  })
  it('drags navigation within bounds and stops resizing after pointer release', async () => {
    await start()
    const divider = screen.getByRole('separator', { name: 'Resize left navigation' })
    divider.setPointerCapture = vi.fn()
    divider.hasPointerCapture = vi.fn(() => true)
    divider.releasePointerCapture = vi.fn()
    function pointer(type: string, clientX: number) {
      fireEvent(divider, Object.assign(new Event(type, { bubbles: true }), { pointerId: 1, button: 0, clientX }))
    }
    pointer('pointerdown', 225)
    pointer('pointermove', 305)
    expect(divider).toHaveAttribute('aria-valuenow', '305')
    pointer('pointermove', 800)
    expect(divider).toHaveAttribute('aria-valuenow', '350')
    pointer('pointerup', 800)
    pointer('pointermove', 170)
    expect(divider).toHaveAttribute('aria-valuenow', '350')
    expect(divider.releasePointerCapture).toHaveBeenCalledWith(1)
  })
  it('widens the inspector to the left without resizing navigation and resets on double-click', async () => {
    await start(); await previewExample()
    const divider = screen.getByRole('separator', {name:'Resize record inspector'})
    const inspector = screen.getByLabelText('Record inspector')
    const initial = Number(divider.getAttribute('aria-valuenow'))
    fireEvent.keyDown(divider,{key:'Home'})
    expect(inspector).toHaveStyle({width:'240px'})
    fireEvent.keyDown(divider,{key:'ArrowLeft'})
    expect(inspector).toHaveStyle({width:'250px'})
    divider.setPointerCapture = vi.fn()
    for (const [type,x] of [['pointerdown',700],['pointermove',650]] as const) {
      fireEvent(divider,Object.assign(new Event(type,{bubbles:true}),{pointerId:1,button:0,clientX:x}))
    }
    expect(inspector).toHaveStyle({width:'300px'})
    expect(screen.getByLabelText('Workspace explorer')).toHaveStyle({width:'225px'})
    fireEvent.pointerCancel(divider)
    fireEvent.doubleClick(divider)
    expect(inspector).toHaveStyle({width:initial+'px'})
    fireEvent.click(screen.getByRole('button',{name:'Close inspector'}))
    expect(divider).not.toBeInTheDocument()
  })
  it('copies inspected objects as JSON and plain values without added quotes', async () => {
    vi.mocked(api.getExample).mockResolvedValue([{ id: 'synthetic-1', sex: { id: 'NCIT:C16576', label: 'Female' } }])
    await start(); await previewExample()
    fireEvent.click(screen.getByRole('button', { name: 'View details' }))
    const inspector = screen.getByLabelText('Record inspector')
    fireEvent.click(within(inspector).getByRole('button', { name: 'Copy inspected value' }))
    await waitFor(() => expect(writeText).toHaveBeenLastCalledWith(JSON.stringify({ id: 'NCIT:C16576', label: 'Female' }, null, 2)))
    fireEvent.click(screen.getByRole('button', { name: 'synthetic-1' }))
    fireEvent.click(within(inspector).getByRole('button', { name: 'Copy inspected value' }))
    await waitFor(() => expect(writeText).toHaveBeenLastCalledWith('synthetic-1'))
    fireEvent.click(screen.getByRole('button', { name: 'Close inspector' }))
    expect(screen.queryByLabelText('Record inspector')).not.toBeInTheDocument()
    menu('inspector')
    expect(screen.getByLabelText('Record inspector')).toHaveTextContent('synthetic-1')
    fireEvent.click(screen.getByRole('button', { name: 'Close inspector' }))
    fireEvent.click(screen.getByRole('button', { name: 'View details' }))
    expect(screen.getByLabelText('Record inspector')).toHaveTextContent('Female')
  })
  it('shows the default output location before submission', async () => {
    await start()
    expect(screen.getByText('/synthetic/app/runs')).toBeInTheDocument()
    expect(screen.getByText(/Each run gets its own/)).toBeInTheDocument()
  })
  it('cancels the selected queued run rather than the active run', async () => {
    const running = { ...completed, id: 'active', status: 'running' as const }
    const pending = { ...completed, id: 'pending', status: 'queued' as const }
    vi.mocked(api.listJobs).mockResolvedValue([running, pending])
    vi.mocked(api.cancelJob).mockResolvedValue({ ...pending, status: 'cancelled' })
    await start()
    fireEvent.click(screen.getByRole('button', { name: 'Actions for pxf2bff pending' }))
    fireEvent.click(within(screen.getByRole('group', { name: 'Actions for pxf2bff pending' })).getByRole('button', { name: 'Remove from queue' }))
    await waitFor(() => expect(api.cancelJob).toHaveBeenCalledWith('pending'))
    expect(api.cancelJob).toHaveBeenCalledTimes(1)
  })
  it('toolbar cancellation targets the selected one of four running jobs', async () => {
    const runs = Array.from({length: 4}, (_, index) => ({...completed, id: `running-${index}`, status: 'running' as const}))
    vi.mocked(api.listJobs).mockResolvedValue(runs)
    vi.mocked(api.cancelJob).mockResolvedValue({...runs[2], status: 'cancelled'})
    await start()
    expect(screen.queryByRole('button', {name: 'Cancel selected run'})).not.toBeInTheDocument()
    fireEvent.click(screen.getAllByRole('button', {name: /^pxf2bff running/})[2])
    fireEvent.click(screen.getByRole('button', {name: 'Cancel selected run'}))
    await waitFor(() => expect(api.cancelJob).toHaveBeenCalledWith('running-2'))
    expect(api.cancelJob).toHaveBeenCalledTimes(1)
  })
  it('does not cancel when confirmation is declined', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([{ ...completed, status: 'running' }])
    vi.mocked(confirmAction).mockResolvedValue(false)
    await start(); fireEvent.click(screen.getByRole('button', { name: 'Actions for pxf2bff run1' })); fireEvent.click(screen.getByRole('button', { name: 'Cancel run' }))
    await waitFor(() => expect(confirmAction).toHaveBeenCalled())
    expect(api.cancelJob).not.toHaveBeenCalled()
  })
  it('bulk cancellation uses the pending-only API', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([{ ...completed, status: 'queued' }])
    vi.mocked(api.cancelPendingJobs).mockResolvedValue([])
    await start(); fireEvent.click(screen.getByRole('button', { name: 'Cancel all pending' }))
    await waitFor(() => expect(api.cancelPendingJobs).toHaveBeenCalledOnce())
    expect(api.cancelJob).not.toHaveBeenCalled()
  })
  it('opens the output folder for the chosen completed run', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([completed])
    await start(); fireEvent.click(screen.getByRole('button', { name: 'Actions for pxf2bff run1' })); fireEvent.click(screen.getByRole('button', { name: 'Open output folder' }))
    expect(revealRun).toHaveBeenCalledWith('run1')
  })
  it('collapses and reopens the left navigation from the toolbar', async () => {
    await start()
    fireEvent.click(screen.getByRole('button', { name: 'Collapse left navigation' }))
    expect(screen.queryByRole('complementary', { name: 'Workspace explorer' })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Expand left navigation' })).toHaveAttribute('aria-expanded', 'false')
    fireEvent.click(screen.getByRole('button', { name: 'Expand left navigation' }))
    expect(screen.getByRole('complementary', { name: 'Workspace explorer' })).toBeInTheDocument()
  })
  it('deletes history only after confirmation', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([completed])
    vi.mocked(api.deleteJob).mockResolvedValue({})
    await start()
    expect(screen.queryByRole('button', { name: 'Delete from history' })).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Actions for pxf2bff run1' }))
    fireEvent.click(screen.getByRole('button', { name: 'Delete from history' }))
    await waitFor(() => expect(api.deleteJob).toHaveBeenCalledWith('run1'))
    expect(confirmAction).toHaveBeenCalledWith('Delete run from history?', expect.stringContaining('kept on disk'))
    await waitFor(() => expect(screen.queryByRole('button', { name: 'Actions for pxf2bff run1' })).not.toBeInTheDocument())
  })
  it('offers separate confirmed disk deletion with the output path', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([{ ...completed, directory: '/synthetic/run/outputs' }])
    vi.mocked(api.deleteJobFiles).mockResolvedValue({})
    await start()
    fireEvent.click(screen.getByRole('button', { name: 'Actions for pxf2bff run1' }))
    expect(screen.getByRole('button', { name: 'Delete from history' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Delete run and output files' }))
    await waitFor(() => expect(api.deleteJobFiles).toHaveBeenCalledWith('run1'))
    expect(api.deleteJob).not.toHaveBeenCalled()
    expect(confirmAction).toHaveBeenCalledWith('Permanently delete run and output files?', expect.stringContaining('/synthetic/run/outputs'))
  })
  it('does not delete files when confirmation is declined', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([completed])
    vi.mocked(confirmAction).mockResolvedValue(false)
    await start()
    fireEvent.click(screen.getByRole('button', { name: 'Actions for pxf2bff run1' }))
    fireEvent.click(screen.getByRole('button', { name: 'Delete run and output files' }))
    await waitFor(() => expect(confirmAction).toHaveBeenCalled())
    expect(api.deleteJobFiles).not.toHaveBeenCalled()
  })
  it('offers bulk actions in the toolbar and reports skipped and failed runs', async () => {
    vi.mocked(api.deleteAllJobs).mockResolvedValue({deleted:['done'],skipped:['active'],failed:[{id:'blocked',message:'Output folder contains unrecognized files'}]})
    await start()
    fireEvent.click(screen.getByRole('button', {name:'Delete all runs'}))
    fireEvent.click(screen.getByRole('button', {name:'Delete all run files'}))
    await waitFor(() => expect(api.deleteAllJobs).toHaveBeenCalledWith(true))
    expect(await screen.findByText('1 run deleted with their output files. 1 active run kept.')).toBeInTheDocument()
    expect(screen.getByRole('alert')).toHaveTextContent('unrecognized files')
  })
  it('uses the same confirmation for native bulk history deletion', async () => {
    vi.mocked(confirmAction).mockResolvedValue(false)
    await start(); menu('delete-history')
    await waitFor(() => expect(confirmAction).toHaveBeenCalledWith('Delete all finished runs from history?', expect.any(String)))
    expect(api.deleteAllJobs).not.toHaveBeenCalled()
  })
  it('disables active run deletion and dismisses actions with Escape', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([{ ...completed, status: 'running' }])
    await start()
    const trigger = screen.getByRole('button', { name: 'Actions for pxf2bff run1' })
    fireEvent.click(trigger)
    expect(screen.getByRole('button', { name: 'Delete from history' })).toBeDisabled()
    expect(screen.getByRole('button', { name: 'Delete run and output files' })).toBeDisabled()
    fireEvent.keyDown(document, { key: 'Escape' })
    expect(trigger).toHaveFocus()
    expect(trigger).toHaveAttribute('aria-expanded', 'false')
  })
  it('folds Sources and Runs independently', async () => {
    await start()
    fireEvent.click(screen.getByRole('button', { name: 'Sources' }))
    expect(screen.getByRole('button', { name: 'Sources' })).toHaveAttribute('aria-expanded', 'false')
    expect(screen.getByLabelText('Find runs')).toBeVisible()
    fireEvent.click(screen.getByRole('button', { name: /^Runs/ }))
    expect(screen.getByLabelText('Find runs')).not.toBeVisible()
    fireEvent.click(screen.getByRole('button', { name: 'Sources' }))
    expect(screen.getByText('Select files or load an example.')).toBeVisible()
    expect(screen.getByLabelText('Find runs')).not.toBeVisible()
  })
  it('restores a failed configuration without automatically resubmitting input', async () => {
    vi.mocked(api.listJobs).mockResolvedValue([{ ...completed, conversion: 'csv2bff', options: { separator: '\t' }, status: 'failed' }])
    await start(); fireEvent.click(screen.getByRole('button', { name: 'Actions for csv2bff run1' })); fireEvent.click(screen.getByRole('button', { name: 'Set up again' }))
    await screen.findByText(/Configuration restored/)
    expect(screen.getByLabelText('Source format')).toHaveValue('csv')
    expect(api.submitJob).not.toHaveBeenCalled()
  })
})
