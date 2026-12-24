import { lazy, Suspense, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import * as api from './api'
import { openExternal, revealRun, selectPaths, connection, confirmAction, saveMappingCopy, installOhdsi, downloadOhdsi, cancelOhdsiDownload, resourceDirectory, chooseResourceDirectory, projectFile, finishQuit, type DownloadProgress } from './desktop'
import DataView, { type Inspection } from './components/DataView'
import { InspectedObject } from './components/RecordView'
import PaneDivider, { InspectorPane } from './components/PaneDivider'
import { fileSize as size } from './downloads'
import ConversionReport, { BeaconInputVersion } from './components/ConversionReport'
import RunComparison from './components/RunComparison'
import DataFlow from './components/DataFlow'
import TerminologyReview from './components/TerminologyReview'
import { TerminologyPane, type TermSearchRequest } from './components/TermSearch'
import InspectorSearch from './components/InspectorSearch'
import Resources from './components/Resources'
import ConceptDetails from './components/ConceptDetails'
import About from './components/About'
import { useDesktopUpdates } from './components/DesktopUpdates'
import { Sources, RunFilter, RunsTitle, RunSummary } from './components/WorkspaceTree'
import RunActions from './components/RunActions'
import CopyButton from './components/CopyButton'
import ConversionPanel from './components/ConversionPanel'
import { mappingTarget } from './mappingEdits'
import UserSettings from './components/UserSettings'
const MappingEditor = lazy(() => import('./components/MappingEditor'))
import type { Artifact, Conversion, Draft, FileHandle, Job, Preview, Resource, ReviewScope } from './types'
import { readSettings, saveSettings } from './settings'
import { useRunReview } from './useRunReview'
import { readSample } from './sample'
import { auditDestinations } from './terminology'
import { isTauri } from '@tauri-apps/api/core'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { listen } from '@tauri-apps/api/event'
import { Plus, FolderOpen, FileText, Save, Square, Database, Search, Settings as SettingsIcon, BookOpen, GitFork, Columns2, ArrowRightLeft, PanelLeftClose, PanelLeftOpen, Trash2, RotateCcw, LoaderCircle, X, Pencil, ClipboardPaste, Eye, GitBranch, TriangleAlert, ListChecks, Files, ChartColumn } from 'lucide-react'

type Tab = 'Data flow' | 'Input' | 'Conversion' | 'Mapping' | 'Outputs' | 'Report' | 'Terminology Review' | 'Warnings' | 'Compare'
const tabIcons = { 'Data flow': GitFork, Input: FileText, Conversion: ArrowRightLeft, Mapping: GitBranch, Outputs: Files, Report: ChartColumn, 'Terminology Review': ListChecks, Warnings: TriangleAlert, Compare: Columns2 }
type MissingSource = { role: string; path: string; directory: boolean; index?: number }
type Project = { file: FileHandle; settings: Draft; files: Record<string, FileHandle[]>; jsonInput?: string; mapping?: string; mappingDirty?: boolean; destination?: FileHandle; missing: MissingSource[]; runs: string[] }
const busy = (job: Job) => ['queued', 'running', 'cancelling'].includes(job.status)
const DEFAULT: Draft = { conversion: '', options: {}, output: {} }

export default function App() {
  const [routes, setRoutes] = useState<Conversion[]>([])
  const [jobs, setJobs] = useState<Job[]>([])
  const [runQuery, setRunQuery] = useState('')
  const [resources, setResources] = useState<Resource[]>([])
  const [draft, setDraft] = useState<Draft>(DEFAULT)
  const [files, setFiles] = useState<Record<string, FileHandle[]>>({})
  const [collapsedGroups, setCollapsedGroups] = useState<Record<string, boolean>>({})
  const [navigationWidth, setNavigationWidth] = useState(225)
  const toggleGroup = (name: string) => setCollapsedGroups((current) => ({ ...current, [name]: !current[name] }))
  const [destination, setDestination] = useState<FileHandle>()
  const [outputRoot, setOutputRoot] = useState('')
  const [pendingAction, setPendingAction] = useState<string>()
  const [resourceInstalling, setResourceInstalling] = useState(false)
  const [resourcePath, setResourcePath] = useState('')
  const [resourceChanging, setResourceChanging] = useState(false)
  const [downloadProgress, setDownloadProgress] = useState<DownloadProgress>()
  const [downloadCancelling, setDownloadCancelling] = useState(false)
  const [{tab, scope, runFlow, reportStage}, navigate] = useState<{tab: Tab; runFlow?: boolean; reportStage?:string; scope?: ReviewScope | 'all'}>({tab:'Conversion'})
  const setTab = (next: Tab, scope?: ReviewScope | 'all') => navigate({tab:next, scope})
  const workspace = useRef<HTMLDivElement>(null)
  const reportScroll = useRef(0)
  const [aboutOpen, setAboutOpen] = useState(false)
  const [section, setSection] = useState<'workspace' | 'resources' | 'settings' | 'terminology'>('workspace')
  const [lookup, setLookup] = useState<{id:number; request?:TermSearchRequest; backTo?:string}>({id:0})
  function searchFromWorkspace(request: TermSearchRequest) {
    const backTo = tab === 'Terminology Review' ? 'review' : tab.toLowerCase()
    setLookup(previous=>({id:previous.id+1,request,backTo}))
    setSection('terminology')
  }
  useEffect(()=>{
    // Drop any draft-edit callback on leaving search. The page retains its
    // query and results but a later visit must not edit a stale mapping.
    if (section !== 'terminology') setLookup(current=>current.request ? {id:current.id} : current)
  },[section])
  const closePane = () => setSection('workspace')
  const [sourcePreview, setSourcePreview] = useState<{ file: FileHandle; data?: Preview; error?: string }>()
  const [mappingField, setMappingField] = useState<string>()
  const [pasteInput, setPasteInput] = useState(false)
  const [resultPreview, setResultPreview] = useState<{ job: string; id: string; data?: Preview; error?: string }>()
  const previewRequest = useRef(0)
  function resetPreviews() {
    previewRequest.current += 1
    setSourcePreview(undefined); setResultPreview(undefined); setInspection(undefined)
  }
  function inspect(value: Inspection) { setInspection(value); setSettings((current) => ({ ...current, inspector: true })) }
  async function inspectSource(file: FileHandle) {
    const request = ++previewRequest.current
    setSourcePreview({ file }); setInspection(undefined); setTab('Input'); setSection('workspace')
    try {
      const data = await api.inputPreview(file.id)
      if (request === previewRequest.current) setSourcePreview({ file, data })
    } catch (reason) {
      if (request === previewRequest.current) setSourcePreview({ file, error: (reason as Error).message })
    }
  }
  async function inspectOutput(runId: string, id: string) {
    const selected = jobs.find((item) => item.id === runId)
    if (id === 'conversion-report' && selected?.result?.meta.conversionReport?.stages.length) {
      setSelectedJob(runId); setTab('Report'); setSection('workspace')
      return
    }
    if (['term-audit', 'term-audit-tsv'].includes(id) && selected?.result?.meta.terminologyAudit) {
      setSelectedJob(runId); setTab('Terminology Review'); setSection('workspace')
      return
    }
    const request = ++previewRequest.current
    setSelectedOutput(id); setResultPreview({ job: runId, id }); setInspection(undefined)
    try {
      const data = await api.outputPreview(runId, id)
      if (request === previewRequest.current) setResultPreview({ job: runId, id, data })
    } catch (reason) {
      if (request === previewRequest.current) setResultPreview({ job: runId, id, error: (reason as Error).message })
    }
  }
  async function installOhdsiResource(download = false) {
    setResourceInstalling(true)
    setDownloadCancelling(false)
    setDownloadProgress(download ? { completedBytes: 0, totalBytes: ohdsi?.byteSize || 0 } : undefined)
    try {
      const installed = download ? await downloadOhdsi(setDownloadProgress) : await installOhdsi()
      if (!installed) return
      const [nextResources, nextRoutes] = await Promise.all([api.getResources(), api.getConversions()])
      setResources(nextResources); setRoutes(nextRoutes)
      setMessage('The verified OHDSI terminology database is installed.')
    } finally {
      setResourceInstalling(false)
      setDownloadProgress(undefined)
      setDownloadCancelling(false)
    }
  }
  async function changeResourceFolder() {
    setResourceChanging(true)
    try {
      const directory = await chooseResourceDirectory()
      if (!directory) return
      setResourcePath(directory)
      const [nextResources, nextRoutes] = await Promise.all([api.getResources(), api.getConversions()])
      setResources(nextResources); setRoutes(nextRoutes)
      setMessage('Resource folder changed. Existing files were not moved.')
    } finally { setResourceChanging(false) }
  }
  const [inspection, setInspection] = useState<Inspection>()
  const [selectedJob, setSelectedJob] = useState('')
  const [selectedOutput, setSelectedOutput] = useState('')
  const [comparison, setComparison] = useState<{reference:string; selected:string}>()
  const [mapping, setMapping] = useState('')
  const [mappingDirty, setMappingDirty] = useState(false)
  const mappingEpoch = useRef(0)
  const [jsonInput, setJsonInput] = useState('')
  const [project, setProject] = useState<FileHandle>()
  const [projectRuns, setProjectRuns] = useState<string[]>([])
  const [missingSources, setMissingSources] = useState<MissingSource[]>([])
  const [savedProject, setSavedProject] = useState<{configuration: string; jsonInput: string; mapping: string} | null>(null)
  const [projectBusy, setProjectBusy] = useState(false)
  const projectSaving = useRef(false)
  const [projectPrompt, setProjectPrompt] = useState<(() => Promise<void>) | null>(null)
  const projectPromptRef = useRef(false)
  // Job polling must not repeatedly serialize potentially large pasted inputs.
  const projectSnapshot = {configuration: JSON.stringify({draft, files, mappingDirty, destination, projectRuns, missingSources}), jsonInput, mapping}
  const projectDirty = !!savedProject && (savedProject.configuration !== projectSnapshot.configuration || savedProject.jsonInput !== jsonInput || savedProject.mapping !== mapping)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const windowTitle = project
    ? `${project.filename.replace(/\.cpheno$/i, '')}${projectDirty ? ' *' : ''} - Convert-Pheno`
    : 'Convert-Pheno'
  useEffect(() => {
    if (isTauri()) void getCurrentWindow().setTitle(windowTitle).catch((reason: Error) => setError(reason.message))
  }, [windowTitle])
  const [submitting, setSubmitting] = useState(false)
  const [loadingExample, setLoadingExample] = useState(false)
  const exampleRequest = useRef(0)
  // An example can turn auditing on, but must not silently enable it for
  // a replacement file. An explicit choice or a saved project takes priority.
  const [exampleInput, setExampleInput] = useState<{autoAudit:boolean}>()
  // Permission to keep field values belongs to this run, not the project.
  const [reportExamples, setReportExamples] = useState(false)
  function useOwnInput() {
    setReportExamples(false)
    setExampleInput(undefined)
    if (!exampleInput?.autoAudit) return
    setDraft(current => current.options.term_audit === 'xlsx'
      ? {...current, options:{...current.options, term_audit:'none'}} : current)
  }
  function stopExample() {
    exampleRequest.current++
    setLoadingExample(false)
  }
  const [settings, setSettings] = useState(readSettings)
  const updates = useDesktopUpdates(settings.checkUpdates)
  const taskPanel = settings.tasks
  const setTaskPanel = (tasks: boolean) => setSettings((current) => ({ ...current, tasks }))
  useEffect(() => {
    try { saveSettings(settings) } catch { setError('Could not save application settings.') }
    const media = window.matchMedia('(prefers-color-scheme: dark)')
    const apply = () => { document.documentElement.dataset.theme = settings.theme === 'system' ? (media.matches ? 'dark' : 'light') : settings.theme }
    apply()
    media.addEventListener('change', apply)
    if (isTauri()) void getCurrentWindow().setTheme(settings.theme === 'system' ? null : settings.theme).catch((reason: Error) => setError(reason.message))
    return () => media.removeEventListener('change', apply)
  }, [settings])
  const [ready, setReady] = useState(false)
  useEffect(() => { if (ready && !savedProject) setSavedProject(projectSnapshot) }, [ready, savedProject, projectSnapshot])
  const route = routes.find((item) => item.id === draft.conversion)
  // Don't reparse a large mapping on every job poll or editor keystroke.
  const loadedMapping = files.mapping?.length && !mappingDirty ? mapping : ''
  const target = useMemo(() => mappingTarget(loadedMapping), [loadedMapping])
  const mappedVersion = target && target.model === route?.target.id ? target.version : undefined
  const versionConflict = mappedVersion && draft.options.output_version && draft.options.output_version !== mappedVersion
    ? 'Your mapping specifies ' + mappedVersion + '. Select ' + mappedVersion + ' (mapping) in Advanced options or edit the mapping.'
    : undefined
  const tableSource = route && ['csv', 'redcap'].includes(route.source.id) ? files.source?.[0] : undefined
  const sampleRoute = tableSource && routes.find(item=>item.source.id===route?.source.id && item.target.id==='beacon')
  const sampleOptions = sampleRoute && Object.fromEntries(sampleRoute.options
    .filter(option => option.name !== 'output_version' || route?.target.id === sampleRoute.target.id)
    .filter(option=>!['term_audit','conversion_report'].includes(option.name) && Object.hasOwn(draft.options,option.name))
    .map(option=>[option.name,draft.options[option.name]]))
  const sourceSelected = sourcePreview && files.source?.some(file => file.id === sourcePreview.file.id)
  const separator = typeof draft.options.separator === 'string' ? draft.options.separator : undefined
  useEffect(() => { if (tab !== 'Mapping') setMappingField(undefined) }, [tab])
  const job = jobs.find((item) => item.id === selectedJob)
  const jobRoute = routes.find((item) => item.id === job?.conversion)
  const {start:startReview, review} = useRunReview(job, draft, mappingEpoch, (text,restore)=>{
    mappingEpoch.current++
    if (restore) setFiles(current=>({...current,mapping:[restore]}))
    setMapping(text); setMappingDirty(!restore); setReportExamples(false)
  })
  const outputs = job?.result?.artifacts || []
  const reportFiles = outputs.filter(file => file.id === 'conversion-report' || file.id.startsWith('term-audit'))
  const dataFiles = outputs.filter(file => !reportFiles.includes(file))
    .sort((a,b) => Number(b.id === 'individuals') - Number(a.id === 'individuals'))
  function outputButton(file: typeof outputs[number]) {
    return <button aria-pressed={selectedOutput === file.id} key={file.id}
      onClick={() => job && void run(() => inspectOutput(job.id, file.id))}>
      <FileText aria-hidden="true" /><strong>{file.filename}</strong>
      <small><span className={`format-label format-${file.kind}`}>{file.kind.toUpperCase()}</span> {size(file.bytes)}</small>
    </button>
  }
  const report = job?.result?.meta.conversionReport
  const audit = job?.result?.meta.terminologyAudit
  useLayoutEffect(() => {
    if (tab !== 'Report' && tab !== 'Terminology Review') reportScroll.current = 0
    if (workspace.current) workspace.current.scrollTop = tab === 'Report' ? reportScroll.current : 0
    if (tab === 'Report' && reportStage) {
      const stage = Array.from(workspace.current?.querySelectorAll<HTMLElement>('[data-stage]') ?? [])
        .find(node => node.dataset.stage === reportStage)
      stage?.scrollIntoView?.({block:'start'})
    }
  }, [tab, job?.id, reportStage])
  const reportFile = outputs.find(file => file.id === 'conversion-report')
  const browsingRun = section === 'workspace' && ((tab === 'Data flow' && runFlow) || ['Outputs', 'Report', 'Terminology Review', 'Warnings', 'Compare'].includes(tab)) && Boolean(job)
  const displayedRoute = browsingRun ? jobRoute : route
  const flowRequest = browsingRun && job ? job : draft
  const tabs: Tab[] = ['Conversion', 'Data flow', 'Input']
  if (route?.input.files.some((file) => file.name === 'mapping')) tabs.push('Mapping')
  if (job?.result?.meta.terminologyAudit) tabs.push('Terminology Review')
  if (report?.stages.length) tabs.push('Report')
  if (job?.result?.warnings.length) tabs.push('Warnings')
  tabs.push('Outputs')
  if (job && jobs.length > 1) tabs.push('Compare')
  const firstPreview = dataFiles.find(file => ['json', 'jsonld', 'csv', 'tsv'].includes(file.kind))
  useEffect(() => {
    if (!tabs.includes(tab)) setTab(['Mapping', 'Input', 'Conversion'].includes(tab) ? 'Conversion' : 'Outputs')
  }, [tab, tabs.join('|')])
  useEffect(() => {
    if (section !== 'workspace' || tab !== 'Outputs' || job?.status !== 'completed' || selectedOutput || !firstPreview) return
    void inspectOutput(job.id, firstPreview.id).catch((reason: Error) => setError(reason.message))
  }, [section, tab, job?.id, job?.status, firstPreview?.id, selectedOutput])
  const active = jobs.filter(busy)
  const ohdsi = resources.find((item) => item.id === 'ohdsi')
  const inspectionText = typeof inspection?.value === 'string' ? inspection.value : JSON.stringify(inspection?.value, null, 2) ?? ''
  const bundledResources = resources.filter((item) => item.id !== 'ohdsi')
  const hasActiveJobs = active.length > 0
  const updateBlocked = hasActiveJobs || submitting ? 'Wait for all conversions to finish before installing.'
    : resourceInstalling || resourceChanging ? 'Finish updating resources before installing.'
    : !ready || loadingExample || projectBusy || pendingAction ? 'Wait for Desktop to finish its current task.'
    : projectDirty ? 'Save or close your project before installing.' : undefined
  const hasJson = Boolean(jsonInput.trim())
  const hasInput = hasJson || Object.values(files).some(items => items.length > 0) || mappingDirty
  const missing = route?.input.files.find(file => file.required && !files[file.name]?.length && !(file.name === 'source' && hasJson))
  const blocked = !ready || !route ? 'Connecting to the conversion engine.'
    : !route.available ? 'Check the required resources.'
    : loadingExample ? 'Loading the example...'
    : missingSources.length ? 'Locate the missing project files before running.'
    : missing && !(mappingDirty && missing.name==='mapping') ? `Select ${missing.label}${missing.name === 'source' && !hasInput ? ' or load the example' : ''} before running.`
    : route.entities.supported.length && draft.output.entities?.length === 0 ? 'Choose at least one Beacon entity.'
    : versionConflict
  const mappingBlock = mappingDirty ? 'Choose Validate mapping in the Mapping tab before running.' : undefined
  const runRank = (item: Job) => ['running', 'cancelling'].includes(item.status) ? 0 : item.status === 'queued' ? 1 : 2
  const routeByName = new Map(routes.map(item=>[item.id,item]))
  const visibleJobs = jobs.filter(item => [item.conversion, routeByName.get(item.conversion)?.label, item.id, item.status, ...item.sources]
    .join(' ').toLowerCase().includes(runQuery.trim().toLowerCase()))
    .sort((a, b) => runRank(a) - runRank(b) || (a.status === 'queued' && b.status === 'queued' ? (a.queuePosition ?? Infinity) - (b.queuePosition ?? Infinity) : b.created - a.created))
  const run = async (action: () => Promise<void>) => { setError(''); setMessage(''); try { await action() } catch (reason) { setError((reason as Error).message) } }
  function selectRoute(next: Conversion, retainInputs = false) {
    stopExample()
    if (!retainInputs || !exampleInput) setReportExamples(false)
    setMessage(''); setError('')
    mappingEpoch.current++
    const options: Draft['options'] = Object.fromEntries(next.options.filter(item => item.default !== undefined).map(item => [item.name, item.default]))
    if (next.options.some(item => item.name === 'conversion_report')) options.conversion_report = true
    if (retainInputs) {
      // The registry defines file roles by source. Metadata can be specific to the target.
      const supported = new Set(next.input.files.map(file => file.name))
      setFiles(current => Object.fromEntries(Object.entries(current).filter(([role]) => supported.has(role))))
      setMissingSources(current => current.filter(item => item.role === 'destination' || supported.has(item.role)))
      if (!supported.has('mapping')) { setMapping(''); setMappingDirty(false) }
      for (const {name} of next.options) {
        if (name === 'output_version' && route?.target.id !== next.target.id) continue
        if (Object.hasOwn(draft.options, name)) options[name] = draft.options[name]
      }
      if (exampleInput?.autoAudit && next.options.some(option=>option.name==='term_audit')) options.term_audit = 'xlsx'
    } else {
      setExampleInput(undefined)
      setFiles({}); setJsonInput(''); setPasteInput(false); setMapping(''); setMappingDirty(false)
      setMissingSources([])
    }
    setDraft({conversion: next.id, output: next.entities.supported.length ? {entities: next.entities.default} : {}, options})
    resetPreviews(); setSelectedJob(''); setSelectedOutput(''); setTab('Conversion')
  }
  async function changeRoute(next: Conversion) {
    const sameSource = route?.source.id === next.source.id
    if (mappingDirty && !(sameSource && next.input.files.some(file => file.name === 'mapping'))
      && !await confirmAction('Discard mapping edits?', 'This conversion cannot use the current mapping. Continue without these edits?')) return
    selectRoute(next, sameSource)
  }
  useEffect(() => {
    let alive = true
    connection().then((service) => { if (alive) setOutputRoot(service.outputRoot) }).catch((reason: Error) => { if (alive) setError(reason.message) })
    resourceDirectory().then((directory) => { if (alive) setResourcePath(directory) }).catch((reason: Error) => { if (alive) setError(reason.message) })
    api.getConversions().then((items) => { if (alive) { setRoutes(items); if (items[0]) selectRoute(items[0]); setReady(true) } }).catch((reason) => { if (alive) setError(reason.message) })
    void api.listJobs().then((items) => { if (alive) setJobs(items) }).catch((reason) => { if (alive) setError(reason.message) })
    return () => { alive = false }
  }, [])

  useEffect(() => {
    let alive = true
    const refresh = () => api.listJobs().then((items) => { if (alive) setJobs(items) }).catch((reason) => { if (alive) setError(reason.message) })
    const timer = window.setInterval(refresh, hasActiveJobs ? 250 : 1500)
    return () => { alive = false; window.clearInterval(timer) }
  }, [hasActiveJobs])

  function chooseOutputFolder(reset: boolean) {
    void run(async () => {
      const selected = reset ? undefined : (await selectPaths(true))[0]
      if (!reset && !selected) return
      setDestination(selected)
      setMissingSources(current => current.filter(item => item.role !== 'destination'))
    })
  }
  async function choose(role: string, directory = false, multiple = false) {
    const selected = await selectPaths(directory, multiple)
    if (!selected.length) return
    stopExample()
    setReportExamples(false)
    const epoch = ++mappingEpoch.current
    setFiles((current) => ({ ...current, [role]: selected }))
    setMissingSources((current) => current.filter((item) => item.role !== role))
    if (role === 'source') { useOwnInput(); setJsonInput(''); setPasteInput(false); resetPreviews() }
    if (role === 'mapping') {
      setMapping(''); setMappingDirty(false)
      const content = await api.inputPreview(selected[0].id)
      if (epoch !== mappingEpoch.current) return
      if (content.truncated) throw new Error('Mapping is too large for the editor; the selected file can still be used for conversion.')
      setMapping(content.text); setMappingDirty(false); setTab('Mapping')
    }
  }
  async function checkedMapping(text: string, headers?: string[]) {
    const epoch = mappingEpoch.current
    const file = await api.post<FileHandle>('/api/mappings', {text, ...(headers ? {headers, profile: route?.source.id} : {})})
    if (epoch !== mappingEpoch.current) throw new Error('The input or mapping changed. Check the current mapping again.')
    // Managed drafts have opaque filenames on disk. Keep the handle for the
    // engine but show a recognizable name throughout the workspace.
    return {...file,filename:'Edited mapping'}
  }
  async function validateMapping(text: string, headers?: string[]) {
    const epoch = mappingEpoch.current
    const file = await checkedMapping(text,headers)
    // A sample may fail or the user may switch inputs while its worker runs.
    return () => {
      if (epoch !== mappingEpoch.current) throw new Error('The input or mapping changed. Check the current mapping again.')
      if (!review?.changes.length) mappingEpoch.current++
      setFiles((current) => ({...current, mapping:[file]})); setMappingDirty(false)
      setMissingSources(current => current.filter(item=>item.role!=='mapping'))
    }
  }
  async function submit(reviewOf?: string) {
    if (!route || submitting) return
    if (blocked) throw new Error(blocked)
    if (mappingBlock && !reviewOf) throw new Error(mappingBlock)
    const epoch = mappingEpoch.current
    setSubmitting(true)
    try {
      const selected = {...files}
      if (reviewOf && mappingDirty) {
        if (!review?.changes.length || !tableSource || reviewOf!==job?.id) throw new Error('Reopen the reviewed run before applying these changes.')
        const sample = readSample(await api.inputPreview(tableSource.id),separator)
        if (!sample.fields.length || sample.note) throw new Error(sample.note || 'Could not check the input header. Select the source file again.')
        if (epoch!==mappingEpoch.current) throw new Error('The input or mapping changed. Check the current mapping again.')
        selected.mapping = [await checkedMapping(mapping,sample.fields)]
      }
      const hasAuxiliaryFiles = Object.entries(selected).some(([role, items]) => role !== 'source' && items.length)
      // JSON plus a mapping uses the same managed-file route as file input.
      // Otherwise the JSON request would silently omit the selected mapping.
      if (jsonInput.trim() && hasAuxiliaryFiles) {
        JSON.parse(jsonInput)
        selected.source = await api.uploadFiles([new File([jsonInput], 'input.json', {type: 'application/json'})])
      }
      const input = jsonInput.trim() && !hasAuxiliaryFiles ? { data: JSON.parse(jsonInput) } : { files: Object.fromEntries(Object.entries(selected).map(([key, value]) => [key, value.map((item) => item.id)])) }
      const created = await api.submitJob({ ...draft, input, ...(destination ? { destination: destination.id } : {}),
        ...(reviewOf ? {reviewOf} : {}),
        ...(draft.options.conversion_report && reportExamples ? {reportExamples:true} : {}) })
      setJobs((current) => [created,...current.filter(item=>item.id!==created.id)])
      if (epoch!==mappingEpoch.current) return
      if (reviewOf) {
        setFiles(selected); setMappingDirty(false)
        setComparison({reference:reviewOf,selected:created.id})
      }
      startReview(tableSource ? created.id : undefined,mapping,draft,selected.mapping?.[0])
      if (!exampleInput) setReportExamples(false)
      setProjectRuns((current) => [...current, created.id])
      setSelectedJob(created.id); setSelectedOutput(''); setTab('Outputs'); resetPreviews()
    } finally { setSubmitting(false) }
  }
  async function cancelRun(item: Job) {
    if (pendingAction) return
    const queued = item.status === 'queued'
    setPendingAction(item.id)
    try {
      if (!await confirmAction(queued ? 'Remove queued run?' : 'Cancel conversion?', `${item.conversion} (${item.id.slice(0, 8)})${queued ? ' will be removed from the queue.' : ' will be stopped. Incomplete outputs are not published.'}`)) return
      const updated = await api.cancelJob(item.id)
      setJobs((current) => current.map((entry) => entry.id === updated.id ? updated : entry))
    } finally { setPendingAction(undefined) }
  }
  async function cancelPending() {
    if (pendingAction) return
    setPendingAction('pending')
    try {
      if (!await confirmAction('Cancel all pending runs?', 'Remove all currently queued runs? The active conversion will continue.')) return
      await api.cancelPendingJobs()
      setJobs(await api.listJobs())
    } finally { setPendingAction(undefined) }
  }
  async function deleteRun(item: Job, fromDisk = false) {
    if (pendingAction) return
    setPendingAction(item.id)
    try {
      if (!await confirmAction(fromDisk ? 'Permanently delete run and output files?' : 'Delete run from history?', fromDisk
        ? `This permanently deletes this run's saved outputs and internal run files. It cannot be undone. Original source files and copies saved elsewhere are not deleted.\n\nOutput folder: ${item.directory || item.outputDirectory || 'Private run folder'}`
        : 'This removes the run from the list. Source files and generated output files are kept on disk.')) return
      if (fromDisk) await api.deleteJobFiles(item.id)
      else await api.deleteJob(item.id)
      setJobs((current) => current.filter((entry) => entry.id !== item.id))
      if (selectedJob === item.id) { setSelectedJob(''); setSelectedOutput(''); resetPreviews(); setTab('Conversion') }
    } finally { setPendingAction(undefined) }
  }
  async function setUpAgain(item: Job) {
    const next = routes.find((entry) => entry.id === item.conversion)
    if (!next) throw new Error('This conversion is not available in the current installation.')
    if (!await confirmAction('Set up this conversion again?', 'Replace the current draft with this run\'s configuration? You will need to reselect the input files and any custom output folder.')) return
    selectRoute(next)
    setDraft({ conversion: item.conversion, options: { ...item.options }, output: { ...item.output } })
    setDestination(undefined); setSection('workspace')
    setMessage('Configuration restored. Reselect your inputs and check the output folder before running again.')
  }
  async function deleteAllRuns(fromDisk: boolean) {
    if (pendingAction) return
    setPendingAction('delete-all')
    try {
      if (!await confirmAction(fromDisk ? 'Permanently delete all finished run files?' : 'Delete all finished runs from history?', fromDisk
        ? 'This permanently deletes saved outputs and internal files for all finished runs, including those previously removed from history. Active runs, original source files and copies saved elsewhere are kept. This cannot be undone.'
        : 'Remove all finished runs from the list? Active runs and all files on disk are kept.')) return
      const result = await api.deleteAllJobs(fromDisk)
      setJobs(await api.listJobs())
      if (result.deleted.includes(selectedJob)) { setSelectedJob(''); setSelectedOutput(''); resetPreviews(); setTab('Conversion') }
      setMessage(`${result.deleted.length} run${result.deleted.length === 1 ? '' : 's'} deleted${fromDisk ? ' with their output files' : ' from history'}. ${result.skipped.length} active run${result.skipped.length === 1 ? '' : 's'} kept.`)
      if (result.failed.length) setError(`${result.failed.length} runs could not be deleted: ${result.failed.map((item) => `${item.id.slice(0,8)}: ${item.message}`).join('; ')}`)
    } finally { setPendingAction(undefined) }
  }
  async function example() {
    if (!route || loadingExample) return
    if (mappingDirty && !await confirmAction('Replace mapping edits?', 'Loading the example will replace the current input and mapping edits.')) return
    const request = ++exampleRequest.current
    const epoch = ++mappingEpoch.current
    setLoadingExample(true)
    try {
      const data = await api.getExample(route.source.id) as { transport?: string; options?: Record<string, unknown>; files?: Array<{role: string;filename: string;content: string}> }
      const selected: Record<string, FileHandle[]> = {}
      let text = ''
      const uploads = data.transport === 'multipart' ? data.files : undefined
      for (const item of uploads || []) {
        if (request !== exampleRequest.current) return
        const bytes = Uint8Array.from(atob(item.content), c => c.charCodeAt(0))
        const handles = await api.uploadFiles([new File([bytes], item.filename)])
        selected[item.role] = [...(selected[item.role] || []), ...handles]
        if (item.role === 'mapping') text = new TextDecoder().decode(bytes)
      }
      if (request !== exampleRequest.current || epoch !== mappingEpoch.current) return
      resetPreviews()
      setFiles(selected); setJsonInput(uploads ? '' : JSON.stringify(data, null, 2))
      setMapping(text); setMappingDirty(false); setPasteInput(false)
      setMissingSources(current => current.filter(item => item.role === 'destination'))
      setExampleInput({autoAudit:true})
      setReportExamples(true)
      const audit = route.options.some(option=>option.name==='term_audit')
      setDraft(current => ({...current, options: {...current.options, ...(uploads ? data.options : {}),
        ...(audit ? {term_audit:'xlsx'} : {})}}))
      setMessage(`${route.source.label} example loaded.${text ? ' Mapping included.' : ''}`)
    } catch (reason) {
      if (request === exampleRequest.current) throw reason
    } finally {
      if (request === exampleRequest.current) setLoadingExample(false)
    }
  }
  async function saveProject(as = false): Promise<boolean> {
    if (projectSaving.current) return false
    if (missingSources.length) throw new Error('Locate the missing project files before saving. The existing project has not been changed.')
    projectSaving.current = true
    setProjectBusy(true)
    try {
    const snapshot = projectSnapshot
    const saved = await projectFile<{file: FileHandle}>('save', { settings: draft,
      files: Object.fromEntries(Object.entries(files).map(([role, items]) => [role, items.map((item) => item.id)])),
      jsonInput, mapping, mappingDirty, destination: destination?.id, runs: projectRuns }, as ? undefined : project?.id)
    if (!saved) return false
    setProject(saved.file); setSavedProject(snapshot)
    setMessage('Project saved. Keep the .cpheno file and its .cpheno.data folder together. External input files remain in their original locations.')
    return true
    } finally { projectSaving.current = false; setProjectBusy(false) }
  }
  async function openProject() {
    const saved = await projectFile<Project>('open')
    if (!saved) return
    if (!routes.some((item) => item.id === saved.settings.conversion)) throw new Error('The saved conversion is not supported by this installation.')
    mappingEpoch.current++
    stopExample()
    setExampleInput(undefined)
    setReportExamples(false)
    setLookup(current=>({id:current.id+1}))
    setDraft(saved.settings); setFiles(saved.files); setJsonInput(saved.jsonInput || ''); setMapping(saved.mapping || '')
    setMappingDirty(!!saved.mappingDirty); setDestination(saved.destination); setProjectRuns(saved.runs)
    startReview(saved.mappingDirty || saved.missing.length ? undefined : saved.runs.at(-1),saved.mapping || '',saved.settings,saved.files.mapping?.[0])
    setMissingSources(saved.missing); setProject(saved.file); setSavedProject(null); setPasteInput(false)
    resetPreviews(); setTab('Conversion'); setSection('workspace'); setSelectedJob('')
    setMessage(saved.missing.length ? 'Project opened. Locate its missing files before converting.' : 'Project opened. Inputs and conversion settings are restored.')
  }
  async function newProject() {
    if (route) selectRoute(route)
    setLookup(current=>({id:current.id+1}))
    setDestination(undefined); setProject(undefined); setProjectRuns([]); setMissingSources([]); setSavedProject(null)
    setSelectedJob(''); resetPreviews(); setSection('workspace')
  }
  async function locateSource(missing: MissingSource) {
    const [file] = await selectPaths(missing.directory)
    if (!file) return
    if (missing.role !== 'destination') { mappingEpoch.current++; setReportExamples(false) }
    if (missing.role === 'destination') setDestination(file)
    else setFiles((current) => {
      const items = [...(current[missing.role] || [])]
      const earlierMissing = missingSources.filter((item) => item.role === missing.role && (item.index ?? 0) < (missing.index ?? 0)).length
      items.splice(Math.max(0, (missing.index ?? items.length) - earlierMissing), 0, file)
      return {...current, [missing.role]: items}
    })
    setMissingSources((current) => current.filter((item) => item !== missing))
  }
  async function guardProject(action: () => Promise<void>) {
    if (projectPromptRef.current) return
    if (projectDirty) { projectPromptRef.current = true; setProjectPrompt(() => action) }
    else await action()
  }
  async function resolveProjectPrompt(choice: 'save' | 'discard' | 'cancel') {
    if (projectBusy) return
    if (choice === 'cancel') { setProjectPrompt(null); projectPromptRef.current = false; return }
    setProjectBusy(true)
    try {
      if (choice === 'save' && !await saveProject()) return
      const next = projectPrompt
      setProjectPrompt(null); projectPromptRef.current = false
      await next?.()
    } finally { setProjectBusy(false) }
  }
  async function quitProject() {
    if (active.length && !await confirmAction('Quit with active conversions?', 'Active and queued conversions will be stopped when the application exits. Keep the app open to let them finish.')) return
    await finishQuit()
  }
  const menuAction = useRef<(id: string) => void>(() => {})
  menuAction.current = (id) => {
    if (updates.open || projectPromptRef.current || projectBusy || projectSaving.current) return
    if (id === 'about') { setAboutOpen(true); return }
    if (aboutOpen && id !== 'quit') return
    if (aboutOpen) setAboutOpen(false)
    const actions: Record<string, () => Promise<void> | void> = {
      updates: updates.check,
      new: () => guardProject(newProject),
      'close-project': () => guardProject(newProject),
      quit: () => guardProject(quitProject),
      reload: () => guardProject(async () => { window.location.reload() }),
      open: () => guardProject(openProject), save: async () => { await saveProject() },
      'save-as': async () => { await saveProject(true) }, run: submit,
      cancel: async () => {
        const target = active.find((item) => item.id === selectedJob)
        if (target) await cancelRun(target)
        else setMessage('Select an active run in Runs to cancel it.')
      },
      'cancel-pending': cancelPending,
      'delete-history': () => deleteAllRuns(false),
      'delete-files': () => deleteAllRuns(true),
      settings: () => setSection('settings'),
      explorer: () => setSettings((value) => ({ ...value, explorer: !value.explorer })),
      inspector: () => setSettings((value) => ({ ...value, inspector: !value.inspector })),
      tasks: () => setSettings((value) => ({ ...value, tasks: !value.tasks })),
      resources: async () => { setResources(await api.getResources()); setSection('resources') },
      docs: () => openExternal('https://cnag-biomedical-informatics.github.io/convert-pheno/'),
      github: () => openExternal('https://github.com/CNAG-Biomedical-Informatics/convert-pheno'),
    }
    if (actions[id]) void run(async () => { await actions[id]() })
  }
  useEffect(() => {
    // Native menus provide navigation and clipboard actions; hide the browser menu.
    const preventContextMenu = (event: MouseEvent) => event.preventDefault()
    const openSearch = (event: KeyboardEvent) => {
      if ((!event.metaKey && !event.ctrlKey) || event.altKey || event.shiftKey || event.key.toLowerCase() !== 'k'
        || event.defaultPrevented || document.querySelector('dialog[open]')) return
      event.preventDefault()
      setSection('terminology')
      document.querySelector<HTMLInputElement>('.term-library input[type="search"]')?.focus()
    }
    document.addEventListener('contextmenu', preventContextMenu)
    document.addEventListener('keydown', openSearch)
    return () => {
      document.removeEventListener('contextmenu', preventContextMenu)
      document.removeEventListener('keydown', openSearch)
    }
  }, [])
  useEffect(() => {
    if (!isTauri()) return
    const subscription = listen<string>('desktop-menu', (event) => menuAction.current(event.payload))
    return () => { void subscription.then((unlisten) => unlisten()) }
  }, [])
  useEffect(() => {
    if (isTauri()) return // Native accelerators already dispatch these actions.
    const listener = (event: KeyboardEvent) => {
      if (!(event.metaKey || event.ctrlKey)) return
      if (event.key === 'Enter') { event.preventDefault(); void run(submit) }
      if (event.key.toLowerCase() === 's') { event.preventDefault(); menuAction.current('save') }
      if (event.key.toLowerCase() === 'o') { event.preventDefault(); menuAction.current('open') }
    }
    window.addEventListener('keydown', listener)
    return () => window.removeEventListener('keydown', listener)
  })

  return <div className="desktop-shell">
    {aboutOpen && <About onClose={() => setAboutOpen(false)} />}
    {updates.dialog(updateBlocked)}
    {projectPrompt && <dialog ref={(node) => { if (node && !node.open) { if (node.showModal) node.showModal(); else node.setAttribute('open', '') } }} aria-modal="true" aria-labelledby="project-prompt-title" className="project-modal" onCancel={(event) => { event.preventDefault(); void resolveProjectPrompt('cancel') }}>
      <h2 id="project-prompt-title">Save changes to {project?.filename || 'Untitled project'}?</h2>
      <p>Your input selections, pasted data, mapping edits and conversion settings have unsaved changes.</p>
      {error && <p role="alert">{error}</p>}
      <div className="input-actions"><button autoFocus disabled={projectBusy} onClick={() => void run(() => resolveProjectPrompt('cancel'))}>Cancel</button><button disabled={projectBusy} onClick={() => void run(() => resolveProjectPrompt('discard'))}>Discard</button><button className="primary" disabled={projectBusy} onClick={() => void run(() => resolveProjectPrompt('save'))}>Save</button></div>
    </dialog>}
    <header className="desktop-titlebar desktop-toolbar">
      <img src="/convert-pheno-toolbar.svg" alt="" /><strong>Convert-Pheno</strong>
      <button aria-label={settings.explorer ? 'Collapse left navigation' : 'Expand left navigation'} title={settings.explorer ? 'Collapse left navigation' : 'Expand left navigation'} aria-expanded={settings.explorer} aria-controls="workspace-navigation" onClick={() => setSettings((value) => ({ ...value, explorer: !value.explorer }))}>{settings.explorer ? <PanelLeftClose aria-hidden="true" /> : <PanelLeftOpen aria-hidden="true" />}</button>
      {displayedRoute ? <div className="route-badges" aria-label="Conversion formats"><span className={`format-label format-${displayedRoute.source.id}`}>{displayedRoute.source.label}</span><span aria-hidden="true">→</span><span className={`format-label format-${displayedRoute.target.id}`}>{displayedRoute.target.label}</span>{browsingRun && job && <span className="run-context">Run {job.id.slice(0, 6)} · {new Date(job.created * 1000).toLocaleString()}</span>}</div>
        : <span className="route-title">{browsingRun ? job?.conversion : 'Connecting to the conversion engine'}</span>}
      {job && busy(job) && <button disabled={Boolean(pendingAction)} onClick={() => void run(() => cancelRun(job))}><Square aria-hidden="true" />Cancel selected run</button>}
      {!settings.explorer && <button aria-label="Terminology search" title="Terminology search" onClick={()=>setSection('terminology')}><Search aria-hidden="true"/></button>}
    </header>
    <div className="desktop-body">
      {settings.explorer && <><aside id="workspace-navigation" className="workspace-tree" aria-label="Workspace explorer" style={{ width: navigationWidth, flexBasis: navigationWidth }}>
        <button className="new-conversion" disabled={!ready || submitting || projectBusy}
          onClick={() => void run(() => guardProject(newProject))}>
          <Plus aria-hidden="true" />New conversion
        </button>
        <div className="workspace-tree-scroll">
        <Sources route={route} files={files} hasJson={hasJson} collapsed={collapsedGroups} toggle={toggleGroup} dirty={mappingDirty}
          active={section !== 'workspace' ? undefined : tab==='Input' ? (sourcePreview?.file.id || (hasJson?'json':undefined))
            : tab==='Mapping' ? (files.mapping?.[0]?.id || 'draft') : undefined}
          onOpen={(role,file) => {
            if (role==='mapping' && (mapping || mappingDirty)) {setTab('Mapping');setSection('workspace')}
            else if (file) void run(()=>inspectSource(file))
            else {resetPreviews();setTab('Input');setSection('workspace')}
          }}/>
        <div className="runs-heading">
          <RunsTitle count={jobs.length} collapsed={collapsedGroups.runs} toggle={()=>toggleGroup('runs')}/>
          <RunActions label="Delete all runs" bulk>
            <button disabled={Boolean(pendingAction)} onClick={() => void run(() => deleteAllRuns(false))}><Trash2 aria-hidden="true" />Delete all from history</button>
            <button className="delete-run" disabled={Boolean(pendingAction)} onClick={() => void run(() => deleteAllRuns(true))}><Trash2 aria-hidden="true" />Delete all run files</button>
          </RunActions>
        </div>
        <div id="run-groups" hidden={collapsedGroups.runs}>
        <RunFilter active={active} query={runQuery} onChange={setRunQuery}/>
        {!jobs.length && !runQuery && <p className="tree-empty">Your runs will appear here.</p>}
        {jobs.some((item) => item.status === 'queued') && <button className="cancel-pending" disabled={Boolean(pendingAction)} onClick={() => void run(cancelPending)}>Cancel all pending</button>}
        <div className="run-tree">{visibleJobs.map((item) => <div key={item.id} className="run-entry" data-selected={browsingRun && selectedJob === item.id || undefined}>
          <RunSummary job={item} route={routeByName.get(item.conversion)} selected={browsingRun && selectedJob === item.id}
            open={()=>{setSelectedJob(item.id);setSelectedOutput('');resetPreviews();setTab('Outputs');setSection('workspace')}}/>
          <RunActions label={`Actions for ${item.conversion} ${item.id}`}>
            {['running', 'queued'].includes(item.status) && <button disabled={Boolean(pendingAction)} onClick={() => void run(() => cancelRun(item))}><Square aria-hidden="true" />{item.status === 'queued' ? 'Remove from queue' : 'Cancel run'}</button>}
            {item.status === 'cancelling' && <span><LoaderCircle aria-hidden="true" />Stopping...</span>}
            {item.status === 'completed' && <button onClick={() => void run(() => revealRun(item.id))}><FolderOpen aria-hidden="true" />Open output folder</button>}
            {['completed', 'failed', 'cancelled', 'interrupted'].includes(item.status) && <button onClick={() => void run(() => setUpAgain(item))}><RotateCcw aria-hidden="true" />Set up again</button>}
            <button className="delete-run" disabled={busy(item) || Boolean(pendingAction)} title={busy(item) ? 'Cancel the run and wait for it to stop first' : undefined} onClick={() => void run(() => deleteRun(item))}><Trash2 aria-hidden="true" />Delete from history</button>
            <button className="delete-run" disabled={busy(item) || Boolean(pendingAction)} onClick={() => void run(() => deleteRun(item, true))}><Trash2 aria-hidden="true" />Delete run and output files</button>
          </RunActions>
        </div>)}{runQuery && !visibleJobs.length && <p className="muted">No matching runs.</p>}</div>
        </div>
        </div>
        <nav className="workspace-nav" aria-label="Application">
          <button aria-current={section==='terminology'} aria-keyshortcuts="Control+k Meta+k" title="Terminology search (Ctrl or Cmd + K)"
            onClick={()=>setSection('terminology')}><Search aria-hidden="true"/>Terminology search</button>
          <button aria-current={section==='resources'} onClick={() => void run(async () => {setResources(await api.getResources());setSection('resources')})}><Database aria-hidden="true" />Resources</button>
          <button aria-current={section==='settings'} onClick={() => setSection('settings')}><SettingsIcon aria-hidden="true" />Settings</button>
          <a href="https://cnag-biomedical-informatics.github.io/convert-pheno/" onClick={(event)=>{event.preventDefault();void openExternal(event.currentTarget.href)}}><BookOpen aria-hidden="true" />Documentation</a>
          <a href="https://github.com/CNAG-Biomedical-Informatics/convert-pheno" onClick={(event)=>{event.preventDefault();void openExternal(event.currentTarget.href)}}><GitFork aria-hidden="true" />GitHub</a>
        </nav>
      </aside>
        <PaneDivider label="Resize left navigation" controls="workspace-navigation" side="left"
          width={navigationWidth} min={170} max={350} initial={225} onResize={setNavigationWidth}/>
      </>}
      <main className="desktop-content">
        {error && <div className="desktop-alert" role="alert">{error}<button aria-label="Dismiss error" title="Dismiss error" onClick={()=>setError('')}><X aria-hidden="true" /></button></div>}
        {message && <div className="desktop-message" role="status">{message}<button aria-label="Dismiss message" title="Dismiss message" onClick={()=>setMessage('')}><X aria-hidden="true" /></button></div>}
        <TerminologyPane key={lookup.id} request={lookup.request} backTo={lookup.backTo} active={section==='terminology'} onClose={closePane}/>
        {section === 'resources' ? <Resources ohdsi={ohdsi} included={bundledResources} folder={resourcePath}
          changingFolder={resourceChanging} activeJobs={hasActiveJobs} installing={resourceInstalling}
          progress={downloadProgress} cancelling={downloadCancelling} onClose={closePane}
          onChangeFolder={() => void run(changeResourceFolder)}
          onInstall={download => void run(() => installOhdsiResource(download))}
          onCancel={() => { setDownloadCancelling(true); void run(cancelOhdsiDownload) }}/>
          : section === 'settings' ? <UserSettings settings={settings} onChange={setSettings} onCheckUpdates={updates.check}
          outputRoot={outputRoot} destination={destination} missingFolder={missingSources.find(item => item.role === 'destination')?.path}
          onLocation={chooseOutputFolder} onClose={closePane}/> : null}
        <div className="workspace-panes" hidden={section!=='workspace'}>
          <nav className="workspace-tabs" aria-label="Workspace views">{tabs.map((item)=>{ const Icon = tabIcons[item]; return <button key={item} aria-current={item===tab?'page':undefined} onClick={()=>{if (item === 'Data flow') navigate({tab:item,runFlow:Boolean(browsingRun)}); else setTab(item);setMessage('')}}><Icon aria-hidden="true" />{item}{item==='Warnings'&&job?.result?.warnings.length ? ` (${job.result.warnings.length})`:''}</button> })}
            {tab === 'Mapping' && review?.changes.length ? <button className="primary back-conversion" onClick={()=>setTab('Terminology Review')}>
              <ListChecks aria-hidden="true"/>Back to review
            </button> : (tab === 'Input' || tab === 'Mapping') && <button className="primary back-conversion" onClick={() => {setTab('Conversion');setMessage('')}}><ArrowRightLeft aria-hidden="true" />Back to conversion</button>}
          </nav>
          <div ref={workspace} className={`workspace-view${tab === 'Mapping' ? ' mapping-workspace' : ''}`}>
            {!!missingSources.length && <section aria-label="Missing project files"><h2>Missing project files</h2>{missingSources.map((item, index) => <p key={index}><code>{item.path}</code> <button onClick={() => void run(() => locateSource(item))}>Locate missing file</button></p>)}</section>}
            {tab === 'Data flow' && displayedRoute && <DataFlow conversion={displayedRoute.id}
              stream={flowRequest.options.stream === true}
              entities={Array.isArray(flowRequest.output.entities) ? flowRequest.output.entities : undefined}
              report={browsingRun ? report : undefined} onReport={stage => navigate({tab:'Report',reportStage:stage})}/>}
            {tab === 'Conversion' && route && <ConversionPanel
              routes={routes} route={route} draft={draft} files={files} destination={destination} outputRoot={outputRoot}
              mappedVersion={mappedVersion} mappingTargetKnown={!!target}
              hasJson={hasJson} mappingDirty={mappingDirty} blocked={blocked || mappingBlock} submitting={submitting}
              loadingExample={loadingExample} exampleLoaded={!!exampleInput}
              reportExamples={reportExamples} onReportExamples={setReportExamples}
              onRoute={next => void run(() => changeRoute(next))} onDraft={next=>{
                if (exampleInput && next.options.term_audit !== draft.options.term_audit) setExampleInput({autoAudit:false})
                setDraft(next)
              }}
              onBrowse={(role, directory, multiple) => void run(() => choose(role, directory, multiple))}
              onPreview={file => { if (file) void run(() => inspectSource(file)); else {resetPreviews(); setTab('Input')} }}
              onMapping={() => setTab('Mapping')} onPaste={() => { resetPreviews(); setPasteInput(true); setTab('Input') }}
              onExample={() => void run(example)} onRun={() => void run(submit)} onResources={() => menuAction.current('resources')}
              onLocation={chooseOutputFolder} />}
            {tab === 'Input' && <section className="input-pane">{sourcePreview ? <>
              <div className="pane-heading"><FileText aria-hidden="true" /><h1>{sourcePreview.file.filename}</h1>
                <button onClick={() => {resetPreviews(); setTab('Input')}}>All inputs</button>
              </div>
              {sourcePreview.data ? <DataView key={sourcePreview.file.id} preview={sourcePreview.data} onInspect={inspect}
                source={sourcePreview.file.filename} conceptFields={route?.source.id === 'omop' ? route.omopConceptFields : []}
                separator={sourceSelected ? separator : undefined}
                onMapping={tableSource && sourceSelected ? name => {setMappingField(name); setTab('Mapping');setMessage('')} : undefined} />
                : sourcePreview.error ? <p role="alert">{sourcePreview.error}</p> : <p role="status">Loading input preview...</p>}
            </> : <>
              {jsonInput && !pasteInput ? <>
                <div className="pane-heading"><h1>Input preview</h1><span className="read-only-label">Read-only preview</span></div>
                <p>This is the {route?.source.label} data selected for conversion. You do not need to paste anything.</p>
                <div className="input-actions"><button onClick={() => setPasteInput(true)}><Pencil aria-hidden="true" />Edit JSON</button></div>
                <DataView preview={{text: jsonInput, truncated: false, kind: 'json'}} onInspect={inspect} />
              </> : <>
              <h1>Input data</h1>
              {!pasteInput && <p>{files.source?.length ? 'Your input files are loaded. Preview them below, then return to Conversion to review and run.' : hasInput ? `Add your ${route?.source.label} source to continue.` : `Add your ${route?.source.label} files, or load an example to see the expected structure.`}</p>}
              <div className="input-actions"><button onClick={() => setTab('Conversion')}><FolderOpen aria-hidden="true" />{files.source?.length ? 'Change files' : 'Add files'}</button>{!hasInput && <button disabled={!route || loadingExample} onClick={() => void run(example)}><FileText aria-hidden="true" />Load example</button>}
                {route?.input.transports.includes('json') && !files.source?.length && !pasteInput && !hasJson && <button onClick={() => setPasteInput(true)}><ClipboardPaste aria-hidden="true" />Paste JSON instead</button>}
              </div>
              {!!Object.values(files).flat().length && <><h2>Selected files</h2><p>Choose a file to preview it without changing the original.</p><div className="input-files">{Object.values(files).flat().map((file) => <button key={file.id} onClick={() => void run(() => inspectSource(file))}><FileText aria-hidden="true" />{file.filename}</button>)}</div></>}
              {route?.input.transports.includes('json') && pasteInput && <div className="paste-input"><h2>{route.source.label} JSON</h2><p id="json-input-help">{route.source.inputShape}. Paste the data itself, not an API request or a filename. Load the example above if you are unsure of the structure.</p><textarea className="code-editor" aria-label="JSON input" aria-describedby="json-input-help" placeholder={`Paste your ${route.source.label} JSON here`} value={jsonInput} onChange={(event) => { useOwnInput(); setJsonInput(event.target.value) }} spellCheck={false}/><div className="input-actions"><button disabled={!jsonInput.trim()} onClick={() => void run(async () => { JSON.parse(jsonInput); setPasteInput(false) })}>View input</button></div><p className="muted">Pasted data is saved in the project's companion data folder.</p></div>}
              </>}
            </>}</section>}
            {tab === 'Mapping' && <>
              {!mapping && !hasInput && <div className="mapping-example"><button disabled={loadingExample} onClick={()=>void run(example)}>Load example</button></div>}
              <Suspense fallback={<p role="status">Loading mapping editor...</p>}>
                <MappingEditor key={route?.id} value={mapping} filename={files.mapping?.[0]?.filename} dirty={mappingDirty}
                  onSearch={searchFromWorkspace} suspended={section!=='workspace'}
                  initialField={mappingField} source={route?.source.id} sourceHandle={tableSource?.id} separator={separator}
                  dictionaryHandle={files.dictionary?.[0]?.id} sampleOptions={sampleOptions}
                  preview={sourceSelected ? sourcePreview?.data : undefined}
                  onChange={text => { mappingEpoch.current++; setMapping(text); setMappingDirty(true); setReportExamples(false) }}
                  onValidate={validateMapping} onSave={saveMappingCopy}/>
              </Suspense>
            </>}
            {tab === 'Outputs' && <section className="output-pane">{!job?<div className="empty-state"><h1>Inspect converted data</h1><p>Configure a conversion or select a previous run.</p></div>:<><div className="pane-heading"><h1>{job.conversion}</h1><span className={`run-state ${job.status}`}>{job.status}</span>{job.status==='completed'&&<button onClick={()=>void run(()=>revealRun(job.id))}>Open containing folder</button>}</div>
              {job.message&&<p role="status">{job.message}</p>}
              {job.status==='completed' && job.reviewOf && jobs.some(other=>other.id===job.reviewOf) &&
                <button className="primary" onClick={()=>{setComparison({reference:job.reviewOf!,selected:job.id});setTab('Compare')}}>
                  <Columns2 aria-hidden="true"/>Compare with original run
                </button>}
              {job.status === 'completed' && <div className="result-summary" aria-label="Output summary">
                {job.result?.meta.beaconInput && <BeaconInputVersion input={job.result.meta.beaconInput}/>}
                {job.result?.meta.outputVersion && jobRoute && <span className={'format-label format-' + jobRoute.target.id}>
                  {jobRoute.target.id === 'beacon' ? 'Beacon' : jobRoute.target.label} {job.result.meta.outputVersion}
                </span>}
                {dataFiles.length > 0 && <span><strong>{dataFiles.length}</strong> output {dataFiles.length === 1 ? 'file' : 'files'}</span>}
                {reportFiles.length > 0 && <span>{reportFiles.length} {reportFiles.length === 1 ? 'report' : 'reports'}</span>}
                <span>{size(outputs.reduce((total, file) => total + file.bytes, 0))}</span>
                {job.result?.warnings.length ? <button onClick={() => setTab('Warnings')}>{job.result.warnings.length} {job.result.warnings.length === 1 ? 'warning' : 'warnings'}</button> : <span>No warnings recorded</span>}
              </div>}
              {(job.directory || job.outputDirectory) && <div className="run-output-location"><strong>{job.status === 'completed' ? 'Saved to' : 'Output destination'}</strong><code>{job.directory || job.outputDirectory}</code></div>}
              <div className="output-workspace"><div className="output-files">
                {dataFiles.length > 0 && <><h2>Converted data</h2>{dataFiles.map(outputButton)}</>}
                {reportFiles.length > 0 && <details key={job.id} open={!dataFiles.length}>
                  <summary>Reports ({reportFiles.length})</summary>
                  {reportFiles.map(outputButton)}
                </details>}
              </div><div className="output-preview">
                {selectedOutput&&resultPreview?.job===job.id&&resultPreview.id===selectedOutput ? <>
                  <div className="output-preview-heading"><strong>{outputs.find((file)=>file.id===selectedOutput)?.filename}</strong><button onClick={()=>void run(()=>api.downloadOutput(job.id,selectedOutput,outputs.find((file)=>file.id===selectedOutput)!.filename))}><Save aria-hidden="true" />Save a copy...</button></div>
                  {resultPreview.data ? <DataView key={`${job.id}:${selectedOutput}`} preview={resultPreview.data} onInspect={inspect} source={outputs.find((file)=>file.id===selectedOutput)?.filename} conceptFields={jobRoute?.target.id === 'omop' ? jobRoute.omopConceptFields : []}/>
                    : resultPreview.error ? <div className="empty-state"><p role="alert">{resultPreview.error}</p><button onClick={() => void inspectOutput(job.id, selectedOutput)}><RotateCcw aria-hidden="true" />Retry preview</button></div>
                    : <p role="status">Loading output preview...</p>}
                </> : <div className="empty-state"><FileText aria-hidden="true" /><h2>{busy(job)?'Conversion in progress':'Your converted files'}</h2><p>{busy(job)?'You can continue navigating while the engine works.':'Select a file on the left to inspect its records or save a copy.'}</p></div>}
              </div></div></>}</section>}
            {(tab === 'Report' || (tab === 'Terminology Review' && scope)) && job && report && report.stages.length > 0 &&
              <div hidden={tab !== 'Report'}>
                <ConversionReport key={job.id} report={report} details={job.result?.meta.reportDetails} decisions={audit?.rows}
                  examplesFor={job.result?.meta.hasReportExamples ? job.id : undefined}
                  routes={routeByName}
                  onSave={reportFile ? () => void run(() => api.downloadOutput(job.id, reportFile.id, reportFile.filename)) : undefined}
                  onReview={audit ? selection => {
                    reportScroll.current = workspace.current?.scrollTop ?? 0
                    setTab('Terminology Review', selection ?? 'all')
                  } : undefined}/>
              </div>}
            {tab === 'Terminology Review' && job && audit && <TerminologyReview
              key={job.id + (scope === 'all' ? ':all' : scope ? ':filtered' : '')} onSearch={searchFromWorkspace} audit={audit}
              destinations={auditDestinations(job)}
              review={review && tableSource && !loadingExample ? {...review,busy:submitting,
                apply:change=>review.apply(change,mapping),remove:index=>void run(async()=>review.remove(index)),
                rerun:()=>void run(()=>submit(job.id)),
                openMapping:column=>{setMappingField(column);setTab('Mapping')},
              } : undefined}
              scope={scope} onBack={() => setTab('Report')} onClearScope={() => setTab('Terminology Review', 'all')}
              report={{...outputs.find(file => file.id === audit.reportArtifactId)!,content:'',encoding:'utf-8'} as Artifact}
              onHelp={() => void run(() => openExternal('https://cnag-biomedical-informatics.github.io/convert-pheno/terminology-search'))}
              onDownload={file => void run(() => api.downloadOutput(job.id,file.id,file.filename))}/>}
            {tab === 'Warnings' && <section className="settings-pane"><h1>Conversion warnings</h1>{job?.result?.warnings.length?<ul>{job.result.warnings.map((warning,index)=><li key={index}>{warning}</li>)}</ul>:<p>No warnings are recorded for this selection.</p>}</section>}
            {tab === 'Compare' && job && <RunComparison jobs={jobs} current={job} routes={routeByName}
              reference={comparison?.selected === job.id ? comparison.reference : undefined}
              onChoose={(reference,selected) => {
                setComparison({reference,selected})
                if (selected !== job.id) {
                  setSelectedJob(selected); setSelectedOutput(''); resetPreviews()
                }
              }}/>}
          </div>
        </div>
      </main>
      <InspectorPane navigation={settings.explorer ? navigationWidth : 0}>
      {settings.inspector && section === 'workspace' && (tab === 'Input' || tab === 'Outputs') && <>
        <div className="pane-heading">
          <h2>Inspector</h2>
          {inspection && <CopyButton text={inspectionText} label="Copy inspected value" />}
          <button onClick={()=>setSettings(current => ({...current, inspector: false}))} aria-label="Close inspector"><X aria-hidden="true"/></button>
        </div>
        {inspection ? <>
          <h3>{inspection.name}</h3>
          {inspection.source && <p className="inspection-source">{inspection.source} · row {inspection.row}</p>}
          {inspection.conceptId === undefined && <InspectorSearch value={inspection.value} onSearch={searchFromWorkspace}/>}
          {inspection.value && typeof inspection.value === 'object'
            ? <InspectedObject key={JSON.stringify([inspection.source,inspection.row,inspection.name])} name={inspection.name} value={inspection.value} text={inspectionText}/>
            : <pre>{inspectionText}</pre>}
          {inspection.conceptId !== undefined && <ConceptDetails id={inspection.conceptId} onSearch={searchFromWorkspace}/>}
        </> : <p>Select a cell to inspect its value.</p>}
        {job && <details><summary>Run provenance</summary><pre>{JSON.stringify({engine:job.engineVersion,sources:job.fingerprints},null,2)}</pre></details>}
      </>}
      </InspectorPane>
    </div>
    {taskPanel && active.length>0 && <section className="task-panel" aria-label="Tasks"><strong>Tasks</strong>{active.map((item)=><span key={item.id}>{item.conversion}: {item.status}</span>)}<button onClick={()=>setTaskPanel(false)}>Hide</button></section>}
    <footer className="desktop-status"><span><i className={ready?'status-ready':''}/>{ready?'Local engine connected':'Connecting to local engine'}</span>{updates.notice}<span>{mappingDirty?'Mapping has unused edits':'Source files are read-only'} · {routes.length} routes</span></footer>
  </div>
}
