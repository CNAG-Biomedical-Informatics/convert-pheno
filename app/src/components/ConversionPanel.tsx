import { ArrowRight, Check, CircleCheck, ClipboardPaste, Eye, FileText, FlaskConical, FolderOpen, GitBranch, Play } from 'lucide-react'
import type { Conversion, Draft, FileHandle } from '../types'
import ConversionOptions from './ConversionOptions'

type Props = {
  routes: Conversion[]
  route: Conversion
  draft: Draft
  files: Record<string, FileHandle[]>
  hasJson: boolean
  mappingDirty: boolean
  mappedVersion?: string
  mappingTargetKnown: boolean
  destination?: FileHandle
  outputRoot: string
  blocked?: string
  submitting: boolean
  loadingExample: boolean
  exampleLoaded: boolean
  reportExamples: boolean
  onReportExamples: (value: boolean) => void
  onRoute: (route: Conversion) => void
  onDraft: (draft: Draft) => void
  onBrowse: (role: string, directory?: boolean, multiple?: boolean) => void
  onPreview: (file?: FileHandle) => void
  onMapping: () => void
  onPaste: () => void
  onExample: () => void
  onLocation: (reset: boolean) => void
  onRun: () => void
  onResources: () => void
}

export default function ConversionPanel({
  routes, route, draft, files, hasJson, mappingDirty, mappedVersion, mappingTargetKnown, destination, outputRoot, blocked,
  submitting, loadingExample, exampleLoaded, onRoute, onDraft, onBrowse, onPreview, onMapping, onPaste,
  onExample, onLocation, onRun, onResources, reportExamples, onReportExamples,
}: Props) {
  const sources = [...new Map(routes.map(item => [item.source.id, item.source])).values()]
  const hasInput = hasJson || Object.values(files).some(items => items.length > 0) || mappingDirty
  const targets = routes.filter(item => item.source.id === route.source.id)
  const entities = draft.output.entities || []
  const audit = route.options.some(option => option.name === 'term_audit')
  const expected = route.source.kind === 'json' ? route.source.inputShape
    : route.input.files.filter(file => file.required).map(file => file.label).join(' + ')
  const unknownMapping = mappingDirty || (files.mapping?.length && !mappingTargetKnown)
  const fallback = unknownMapping ? undefined : mappedVersion ?? route.target.defaultVersion
  const versionHint = fallback && fallback + (mappedVersion ? ' (mapping)' : ' (default)')
  const version = typeof draft.options.output_version === 'string' ? draft.options.output_version : fallback
  const target = version ? (route.target.id === 'beacon' ? 'Beacon' : route.target.label) + ' ' + version : route.target.label
  const description = entities.length ? (version ? target + ' · ' : '') + entities.join(', ') : target
  const choose = (next?: Conversion) => { if (next) onRoute(next) }

  return <section className="conversion-editor">
    <div className="conversion-grid">
      <section className="conversion-card route-card" aria-labelledby="route-heading">
        <header className="step-heading">
          <span aria-hidden="true">1</span>
          <h1 id="route-heading">Choose a conversion</h1>
          {!hasInput && <button className="primary load-example" disabled={loadingExample} onClick={onExample}>
            <FlaskConical aria-hidden="true" />{loadingExample ? 'Loading example...' : 'Load example'}
          </button>}
        </header>
        <div className="route-fields">
          <label>Source format<select value={route.source.id} onChange={event => choose(routes.find(item => item.source.id === event.target.value))}>
            {sources.map(item => <option value={item.id} key={item.id}>{item.label}</option>)}
          </select></label>
          <span aria-hidden="true"><ArrowRight /></span>
          <label>Target format<select value={route.id} onChange={event => choose(targets.find(item => item.id === event.target.value))}>
            {targets.map(item => <option value={item.id} key={item.id}>{item.target.label}</option>)}
          </select></label>
        </div>
        <p className="source-explanation"><strong>Expected input:</strong> {expected}</p>
        {route.maturity && <p className="maturity">Source profile: {route.maturity}</p>}
        {!route.available && <div className="desktop-alert">{route.unavailableReason}<button onClick={onResources}>Open resources</button></div>}
      </section>

      <section className="conversion-card input-card" aria-labelledby="files-heading">
        <header className="step-heading"><span aria-hidden="true">2</span><h2 id="files-heading">Add your input</h2></header>
        {route.input.files.map(definition => {
          const selected = files[definition.name] || []
          const source = definition.name === 'source'
          const isMapping = definition.name === 'mapping'
          const loaded = (source && hasJson) || selected.length > 0
          const folders = source && ['omop','i2b2','pcornet','sentinel','cbioportal'].includes(route.source.id)
          return <div className="file-selection" key={definition.name}>
            <div>
              <strong>{definition.label}</strong>
              {!definition.required && <span className="optional-file">Optional</span>}
              {loaded
                ? <small className="input-loaded"><Check aria-hidden="true" />{source && hasJson ? 'JSON input loaded.' : selected.map(item => item.filename).join(', ')}</small>
                : definition.description && <small>{definition.description}</small>}
            </div>
            <button onClick={() => onBrowse(definition.name, false, definition.multiple)}><FileText aria-hidden="true" />Browse...</button>
            {folders && <button onClick={() => onBrowse(definition.name, true)}><FolderOpen aria-hidden="true" />Folder...</button>}
            {source && !loaded && route.input.transports.includes('json') && <button onClick={onPaste}><ClipboardPaste aria-hidden="true" />Paste JSON</button>}
            {isMapping && (loaded || mappingDirty) && <button onClick={onMapping}><GitBranch aria-hidden="true" />{mappingDirty ? 'Review edits' : 'Edit mapping'}</button>}
            {isMapping && !loaded && !mappingDirty && !!files.source?.length && ['csv','redcap'].includes(route.source.id) && <button onClick={onMapping}><GitBranch aria-hidden="true" />Create mapping</button>}
            {!isMapping && loaded && <button onClick={() => onPreview(selected.length === 1 ? selected[0] : undefined)}><Eye aria-hidden="true" />{source ? 'Preview input' : 'Preview'}</button>}
          </div>
        })}
        {hasInput && !exampleLoaded && <button className="replace-example" disabled={loadingExample} onClick={onExample}><FlaskConical aria-hidden="true" /> Replace with example</button>}
      </section>

      <section className="conversion-card output-card" aria-labelledby="output-heading">
        <header className="step-heading"><span aria-hidden="true">3</span><h2 id="output-heading">Configure output</h2></header>
        <div className="file-selection">
          <div><strong>Output location</strong><small className="output-path">{destination ? destination.displayPath || destination.filename : outputRoot || 'Locating application output folder...'}</small>
            <small>{destination ? 'A new convert-pheno-<run-id> subfolder will be created here.' : 'Each run gets its own <run-id>/outputs subfolder here.'}</small></div>
          <button onClick={() => onLocation(false)}><FolderOpen aria-hidden="true" />Choose folder...</button>
          {destination && <button onClick={() => onLocation(true)}>Use default folder</button>}
        </div>
        {route.entities.supported.length > 0 && <fieldset><legend>Beacon entities</legend>
          {route.entities.supported.map(entity => {
            const needsSpecimen = route.source.id === 'omop' && entity === 'biosamples'
            return <label key={entity}>
              <input type="checkbox" checked={entities.includes(entity)} aria-label={entity}
                aria-describedby={needsSpecimen ? 'specimen-requirement' : undefined}
                onChange={event => onDraft({...draft, output: {...draft.output, entities: event.target.checked
                  ? [...entities, entity] : entities.filter(item => item !== entity)}})} />
              {entity}
              {needsSpecimen && <span className="muted" id="specimen-requirement">(requires SPECIMEN)</span>}
            </label>
          })}
        </fieldset>}
        {draft.options.conversion_report === true && <div className="keep-report-examples">
          <label><input type="checkbox" checked={reportExamples} onChange={event => onReportExamples(event.target.checked)}
            aria-describedby="report-examples-help"/>Keep field examples in Report</label>
          <small id="report-examples-help">Values may include IDs. They stay in local run history, not in the JSON report.</small>
        </div>}
        {route.options.some(item => item.name !== 'term_audit') &&
          <ConversionOptions definitions={route.options} values={draft.options} versionHint={versionHint}
            onChange={options => onDraft({...draft, options})} />}
      </section>
    </div>

    <section className="review-card" aria-label="Review and convert">
      <div>
        <strong>{route.source.label} <ArrowRight aria-hidden="true" /> {description}{draft.options.term_audit === 'xlsx' && ' + audit'}</strong>
        <p id="run-readiness" aria-live="polite" className={blocked ? 'muted' : 'input-loaded'}>
          {blocked || <><CircleCheck aria-hidden="true" />Ready to run</>}
        </p>
      </div>
      {audit && <label className="enable-audit" title="Record terminology decisions for review and save an Excel report. This adds processing time.">
        <input type="checkbox" aria-label="Create terminology audit (adds processing time)" checked={draft.options.term_audit === 'xlsx'}
          onChange={event => onDraft({...draft, options: {...draft.options, term_audit: event.target.checked ? 'xlsx' : 'none'}})} />
        <span>Create terminology audit<small>Review terms and save Excel report</small></span>
      </label>}
      <button className="primary run-conversion" aria-describedby="run-readiness" disabled={!!blocked || submitting} onClick={onRun}>
        <Play aria-hidden="true" />{submitting ? 'Submitting...' : 'Run conversion'}
      </button>
    </section>
  </section>
}
