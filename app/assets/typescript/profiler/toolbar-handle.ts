import type { Profile, DatabaseData, AjaxData } from './dashboard/types'
import { durationClass } from './pins/metrics'

// The status dot of the collapsed tab. Same rule as the alert dot of the extension's page bar
// (src/shared/page-toolbar.ts, pageTotals): red when a request of the page failed (4xx or 5xx) or a
// job it started failed, orange when something was slow or ran slow queries, green otherwise. It
// reads what the bar already has: the status and duration of the page request (duration is slow
// from the bar's own red threshold, the one durationClass uses), its XHR requests, its failed jobs,
// the slow queries counted against the gem's slow query threshold.
export type ToolbarState = 'ok' | 'warning' | 'error'

export const TOOLBAR_STATE_EVENT = 'profiler:toolbar-state'

export function toolbarState(profile: Profile): ToolbarState {
  const cd = profile.collectors_data || {}
  const ajax = cd['ajax'] as AjaxData | undefined
  const db = cd['database'] as DatabaseData | undefined
  const failedRequest = profile.status >= 400 || (ajax?.requests ?? []).some(r => Number(r.status) >= 400)
  const failedJob = (profile.child_jobs ?? []).some(j => j.status === 'failed')
  if (failedRequest || failedJob) return 'error'
  if (durationClass(profile.duration) === 'profiler-text--error' || (db?.slow_queries ?? 0) > 0) return 'warning'
  return 'ok'
}

const STATE_LABEL: Record<ToolbarState, string> = { ok: '', warning: ' (slow)', error: ' (errors)' }

// The handle is the button of the bar: its label, aria-expanded and dot follow the state. The
// markup and its first values are in the injected page, so that it works before the bundle runs.
export function syncHandle(toggle: HTMLElement, collapsed: boolean, state: ToolbarState | null): void {
  toggle.dataset.collapsed = String(collapsed)
  toggle.setAttribute('aria-expanded', String(!collapsed))
  toggle.setAttribute('aria-label', collapsed ? `Open the bar${state ? STATE_LABEL[state] : ''}` : 'Collapse the bar')
  if (state) toggle.dataset.state = state
}

// The handle is as high as the bar, which grows when the pin zone wraps: the height is set
// through the style object, which a content security policy does not block.
export function followBarHeight(bar: HTMLElement, toggle: HTMLElement, signal: AbortSignal): void {
  const apply = () => {
    const height = Math.round(bar.getBoundingClientRect().height)
    if (height > 0) toggle.style.setProperty('--pf-bar-h', `${height}px`)
  }
  apply()
  if (typeof ResizeObserver === 'undefined') return
  const observer = new ResizeObserver(apply)
  observer.observe(bar)
  signal.addEventListener('abort', () => observer.disconnect())
}
