import { Database, Download, FileInput, Folder, FolderOpen, Library, Package, Square } from 'lucide-react'
import type { DownloadProgress } from '../desktop'
import { fileSize } from '../downloads'
import type { Resource } from '../types'
import DataTable from './DataTable'
import PaneHeader from './PaneHeader'
import SettingsSection from './SettingsSection'

type Props = {
  ohdsi?: Resource
  included: Resource[]
  folder: string
  changingFolder: boolean
  activeJobs: boolean
  installing: boolean
  progress?: DownloadProgress
  cancelling: boolean
  onChangeFolder: () => void
  onInstall: (download: boolean) => void
  onCancel: () => void
  onClose: () => void
}

export default function Resources({
  ohdsi, included, folder, changingFolder, activeJobs, installing, progress, cancelling,
  onChangeFolder, onInstall, onCancel, onClose,
}: Props) {
  const unavailable = included.filter(item => !item.installed).length
  const busy = installing || changingFolder
  const status = installing ? (progress ? 'Downloading' : 'Verifying') : ohdsi?.installed ? 'Installed' : 'Not installed'

  return <section className="settings-pane preferences-pane resources-pane">
    <PaneHeader title="Terminology resources" icon={Library} onClose={onClose}/>
    <SettingsSection title="Athena OHDSI vocabulary" icon={Database} initiallyOpen
      summary={<>{ohdsi?.contentVersion && <>Version {ohdsi.contentVersion} · </>}
        <span>{ohdsi?.byteSize ? fileSize(ohdsi.byteSize) : 'About 3.2 GB'}</span></>}
      status={<span className={`resource-status ${installing ? 'busy' : ohdsi?.installed ? 'installed' : 'missing'}`}>{status}</span>}>
      <p>Use <code>ohdsi.db</code> to look up OMOP concepts. Convert-Pheno checks the file size and SHA-256 checksum before installation.</p>
      <div className="settings-actions">
        <button className={ohdsi?.installed ? undefined : 'primary'} disabled={busy} onClick={() => onInstall(true)}>
          <Download aria-hidden="true"/>{ohdsi?.installed ? 'Download and reinstall' : 'Download and install'}
        </button>
        <button disabled={busy} onClick={() => onInstall(false)}><FileInput aria-hidden="true"/>Install from file...</button>
        {progress && <button disabled={cancelling} onClick={onCancel}>
          <Square aria-hidden="true"/>{cancelling ? 'Cancelling...' : 'Cancel download'}
        </button>}
      </div>
      {progress && <div className="resource-progress">
        <progress aria-label="OHDSI download progress" value={progress.completedBytes} max={progress.totalBytes || 1}/>
        <span>{fileSize(progress.completedBytes)} / {fileSize(progress.totalBytes)}</span>
      </div>}
      {installing && <p role="status">{progress
        ? 'Downloading and checking the database. Keep Convert-Pheno open until installation finishes.'
        : 'Verifying and installing the selected database...'}</p>}
    </SettingsSection>
    <SettingsSection title="Resource folder" icon={Folder} summary={folder || 'Loading...'}>
      <div className="settings-actions">
        <button disabled={busy || activeJobs} onClick={onChangeFolder}>
          <FolderOpen aria-hidden="true"/>{changingFolder ? 'Changing folder...' : 'Change folder...'}
        </button>
      </div>
      <p>Changing the folder does not move existing files.{(installing || activeJobs) && ' Wait for downloads and conversions to finish first.'}</p>
    </SettingsSection>
    <SettingsSection title="Included terminology databases" icon={Package}
      summary={`${included.length} included with Convert-Pheno${unavailable ? ' · ' + unavailable + ' unavailable' : ''}`}>
      <DataTable label="Included databases" rows={included}
        columns={[{label:'Resource', value:item => item.id}, {label:'Version', value:item => item.contentVersion},
          {label:'Status', value:item => item.installed ? 'Included' : 'Unavailable'}]}
        renderRow={item => <tr key={item.id}>
          <td>{item.id.toUpperCase()}</td><td>{item.contentVersion}</td>
          <td><span className={`resource-status ${item.installed ? 'installed' : 'missing'}`}>{item.installed ? 'Included' : 'Unavailable'}</span></td>
        </tr>}/>
    </SettingsSection>
  </section>
}
