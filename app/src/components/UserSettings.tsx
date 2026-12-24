import {
  Folder, FolderOpen, Monitor, Moon, Palette, PanelBottom, PanelLeft, PanelRight,
  RefreshCw, RotateCcw, Settings as SettingsIcon, Sun,
} from 'lucide-react'
import type { Settings } from '../settings'
import type { FileHandle } from '../types'
import JobSettings from './JobSettings'
import PaneHeader from './PaneHeader'
import SettingsSection from './SettingsSection'

const themes = [
  { value: 'light', label: 'Light', icon: Sun },
  { value: 'dark', label: 'Dark', icon: Moon },
  { value: 'system', label: 'System', icon: Monitor },
] as const

const panels = [
  { key: 'explorer', label: 'Workspace explorer', icon: PanelLeft },
  { key: 'inspector', label: 'Record inspector', icon: PanelRight },
  { key: 'tasks', label: 'Task panel', icon: PanelBottom },
] as const

type Props = {
  settings: Settings
  onChange: (settings: Settings) => void
  outputRoot: string
  destination?: FileHandle
  missingFolder?: string
  onLocation: (reset: boolean) => void
  onCheckUpdates: () => void
  onClose: () => void
}

export default function UserSettings({ settings, onChange, outputRoot, destination, missingFolder, onLocation, onCheckUpdates, onClose }: Props) {
  const theme = themes.find(item => item.value === settings.theme)?.label
  const enabled = panels.filter(item => settings[item.key]).length
  const folder = destination?.displayPath || destination?.filename || outputRoot || 'Application folder'

  return <section className="settings-pane preferences-pane">
    <PaneHeader title="Settings" icon={SettingsIcon} onClose={onClose}/>
    <SettingsSection title="Appearance" icon={Palette} initiallyOpen
      summary={`${theme} theme · ${enabled} of ${panels.length} panels enabled`}>
      <fieldset className="settings-choices">
        <legend>Theme</legend>
        <div>
          {themes.map(({ value, label, icon: Icon }) => <label key={value}>
            <input type="radio" name="theme" value={value} checked={settings.theme === value}
              onChange={() => onChange({ ...settings, theme: value })}/>
            <Icon aria-hidden="true"/>{label}
          </label>)}
        </div>
      </fieldset>
      <fieldset className="settings-choices">
        <legend>Workspace panels</legend>
        <div>
          {panels.map(({ key, label, icon: Icon }) => <label key={key}>
            <input type="checkbox" checked={settings[key]}
              onChange={event => onChange({ ...settings, [key]: event.target.checked })}/>
            <Icon aria-hidden="true"/>{label}
          </label>)}
        </div>
      </fieldset>
      <p>The inspector appears in Input and Outputs. The task panel appears during conversions.</p>
    </SettingsSection>
    <JobSettings/>
    <SettingsSection title="Project output folder" icon={Folder}
      summary={missingFolder ? `Folder not found: ${missingFolder}` : folder}>
      <div className="settings-actions">
        <button type="button" onClick={() => onLocation(false)}><FolderOpen aria-hidden="true"/>Choose folder...</button>
        {(destination || missingFolder) && <button type="button" onClick={() => onLocation(true)}>
          <RotateCcw aria-hidden="true"/>Use default folder
        </button>}
      </div>
      <p>Each new run in this project gets its own folder. Existing results and input files stay in place.</p>
    </SettingsSection>
    <SettingsSection title="Desktop updates" icon={RefreshCw}
      summary={settings.checkUpdates ? 'Check at startup' : 'Check manually'}>
      <div className="settings-actions">
        <label><input type="checkbox" checked={settings.checkUpdates}
          onChange={event => onChange({ ...settings, checkUpdates: event.target.checked })}/> Check for updates at startup</label>
        <button type="button" onClick={onCheckUpdates}><RefreshCw aria-hidden="true"/>Check now</button>
      </div>
      <p>Checks contact GitHub. Nothing downloads or installs until you choose to update.</p>
    </SettingsSection>
  </section>
}
