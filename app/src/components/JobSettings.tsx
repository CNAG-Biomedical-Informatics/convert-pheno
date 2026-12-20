import { useEffect, useState } from 'react'
import { Cpu } from 'lucide-react'
import { getJobSettings, updateJobSettings, type JobSettings as SchedulerSettings } from '../api'
import SettingsSection from './SettingsSection'

export default function JobSettings() {
  const [settings, setSettings] = useState<SchedulerSettings>()
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [attempt, setAttempt] = useState(0)
  useEffect(() => {
    let current = true
    setError('')
    getJobSettings().then(value => { if (current) setSettings(value) })
      .catch((reason: Error) => { if (current) setError(reason.message) })
    return () => { current = false }
  }, [attempt])

  async function change(limit: number) {
    setSaving(true); setError('')
    try { setSettings(await updateJobSettings(limit)) }
    catch (reason) { setError((reason as Error).message) }
    finally { setSaving(false) }
  }

  if (!settings) return error ? <>
    <p role="alert">{error}</p>
    <button type="button" onClick={() => setAttempt(value => value + 1)}>Retry loading settings</button>
  </> : <p role="status">Loading conversion settings...</p>

  const { maxConcurrentJobs: jobs, maxAllowedConcurrentJobs: limit } = settings
  return <>
    <SettingsSection title="Jobs" icon={Cpu} summary={jobs === 1 ? 'One job at a time' : `Up to ${jobs} concurrent jobs`}>
      <label className="settings-jobs">Maximum concurrent jobs
        <select value={jobs} disabled={saving}
          aria-describedby="job-settings-help" onChange={event => void change(Number(event.target.value))}>
          {Array.from({ length: limit }, (_, index) => index + 1)
            .map(value => <option key={value} value={value}>{value}{value === 1 ? ' (default)' : ''}</option>)}
        </select>
      </label>
      <p id="job-settings-help">{limit === 1 ? 'This device runs one job at a time.' :
        `This device can run up to ${limit} jobs at once. Each job typically uses one CPU core. Higher limits also require more memory.`}</p>
      {limit > 1 && <p>Lowering the limit lets running jobs finish. It does not reserve CPU cores.</p>}
    </SettingsSection>
    {saving && <p role="status">Saving conversion settings...</p>}
    {error && <p role="alert">{error}</p>}
  </>
}
