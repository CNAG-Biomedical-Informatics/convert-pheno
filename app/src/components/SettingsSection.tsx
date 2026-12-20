import { useId, type ReactNode } from 'react'
import { ChevronRight, type LucideIcon } from 'lucide-react'

type Props = {
  icon: LucideIcon
  title: string
  summary: ReactNode
  status?: ReactNode
  initiallyOpen?: boolean
  children: ReactNode
}

export default function SettingsSection({ icon: Icon, title, summary, status, initiallyOpen, children }: Props) {
  const heading = useId()
  return <details className="settings-section" open={initiallyOpen} onToggle={event => {
    const section = event.currentTarget
    if (section.open && section.matches(':focus-within')) section.scrollIntoView?.({block: 'nearest'})
  }}>
    <summary>
      <Icon aria-hidden="true"/>
      <span className="settings-caption"><strong id={heading}>{title}</strong><small>{summary}</small></span>
      {status}
      <ChevronRight className="settings-chevron" aria-hidden="true"/>
    </summary>
    <div role="region" aria-labelledby={heading} className="settings-body">{children}</div>
  </details>
}
