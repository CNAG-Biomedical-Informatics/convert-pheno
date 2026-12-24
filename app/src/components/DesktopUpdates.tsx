import { useEffect, useRef, useState } from 'react'
import { ArrowRight, CircleCheck, Download, ExternalLink, RefreshCw } from 'lucide-react'
import { version } from '../../package.json'
import {
  cancelUpdate, checkForUpdates, installUpdate, openExternal,
  type UpdateCheck, type UpdateProgress,
} from '../desktop'
import { fileSize } from '../downloads'
import Modal from './Modal'

const releases = 'https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases/latest'
const errorText = (error: unknown) => error instanceof Error ? error.message : String(error)

export function useDesktopUpdates(checkAtStartup: boolean) {
  const [open, setOpen] = useState(false)
  const [result, setResult] = useState<UpdateCheck>()
  const [error, setError] = useState('')
  const checking = useRef(false)
  const onLaunch = useRef(checkAtStartup)

  async function check(manual = true) {
    if (manual) setOpen(true)
    if (checking.current) return
    checking.current = true
    setResult(undefined)
    setError('')
    try { setResult(await checkForUpdates()) }
    catch (reason) { setError(errorText(reason)) }
    finally { checking.current = false }
  }

  useEffect(() => {
    if (!onLaunch.current) return
    onLaunch.current = false
    void check(false)
  }, [])

  return {
    open, check: () => void check(),
    notice: !open && result?.available && <button className="update-notice" onClick={() => setOpen(true)}>
      <Download aria-hidden="true"/>Desktop {result.latest} available
    </button>,
    dialog: (blocked?: string) => open && <UpdateDialog result={result} checkError={error}
      blocked={blocked} onClose={() => setOpen(false)} retry={() => void check()}/>,
  }
}

function UpdateDialog({ result, checkError, blocked, onClose, retry }: {
  result?: UpdateCheck; checkError: string; blocked?: string; onClose: () => void; retry: () => void
}) {
  const [progress, setProgress] = useState<UpdateProgress | 'starting'>()
  const [cancelling, setCancelling] = useState(false)
  const [error, setError] = useState('')

  async function install() {
    if (!result?.installable || blocked || progress) return
    setError('')
    setProgress('starting')
    let active = true
    try { await installUpdate(result.latest, value => { if (active) setProgress(value) }) }
    catch (reason) {
      setProgress(undefined)
      setCancelling(false)
      setError(errorText(reason))
    } finally { active = false }
  }

  async function cancel() {
    setCancelling(true)
    try { await cancelUpdate() }
    catch (reason) { setCancelling(false); setError(errorText(reason)) }
  }

  return <Modal title="Desktop updates" className="update-dialog" onClose={onClose} closable={!progress}>
    {result?.available && <div className="update-versions">
      <span>Installed<strong>{version}</strong></span>
      <ArrowRight aria-hidden="true"/>
      <span>Available<strong>{result.latest}</strong></span>
    </div>}
    {!result && !checkError && <p role="status">Checking GitHub Releases…</p>}
    {result && !result.available && <p role="status"><CircleCheck aria-hidden="true"/>No newer release found. You have Desktop {version}.</p>}
    {result?.available && !progress && <p>{!result.installable
      ? 'Use the installer from GitHub Releases to update this copy.'
      : blocked || 'Desktop will download the update, verify its signature and restart.'}</p>}
    {progress === 'starting' ? <p role="status">Starting download…</p>
      : progress === 'installing' ? <p role="status">Installing the update and restarting…</p>
      : progress && <>
        <p role="status">{cancelling ? 'Cancelling download…' : 'Downloading update…'} {fileSize(progress.completedBytes)}
          {progress.totalBytes > 0 && ' of ' + fileSize(progress.totalBytes)}</p>
        <progress aria-label="Update download" max={progress.totalBytes || 1}
          value={progress.totalBytes ? progress.completedBytes : undefined}/>
        <button disabled={cancelling} onClick={() => void cancel()}>Cancel download</button>
      </>}
    {(checkError || error) && <p role="alert">{error || checkError}</p>}
    {!progress && <div className="update-actions">
      {(result?.available || checkError) && <button className="cell-link" onClick={() => {
        void openExternal(releases).catch(reason => setError(errorText(reason)))
      }}><ExternalLink aria-hidden="true"/>GitHub Releases</button>}
      <button onClick={onClose}>{result?.installable ? 'Later' : 'Close'}</button>
      {checkError && <button onClick={() => {setError(''); retry()}}><RefreshCw aria-hidden="true"/>Try again</button>}
      {result?.installable && <button className="primary" disabled={!!blocked} onClick={() => void install()}>
        <Download aria-hidden="true"/>Install and restart
      </button>}
    </div>}
  </Modal>
}
