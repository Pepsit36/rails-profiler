import type { AjaxData, CacheData, DatabaseData, HttpData, LogData, PerformanceData, Profile, ViewData } from '../dashboard/types'
import { allocatedObjects } from '../dashboard/utils'

// The numbers the toolbar already shows, readable from the profile of the current page. A
// pinned metric takes the value of the page being displayed, so it changes at every page; one
// the profile does not carry (value returns null) is shown greyed out with a dash.
export interface MetricDef {
  id: string
  label: string
  value: (profile: Profile) => number | null
  format: (value: number) => string
  className?: (value: number, profile: Profile) => string
}

export function statusClass(status: number): string {
  if (status >= 200 && status < 300) return 'profiler-text--success'
  if (status >= 300 && status < 400) return 'profiler-text--warning'
  if (status >= 400) return 'profiler-text--error'
  return ''
}

export function durationClass(duration: number): string {
  if (duration < 100) return 'profiler-text--success'
  if (duration < 500) return 'profiler-text--warning'
  return 'profiler-text--error'
}

const data = <T,>(profile: Profile, key: string) => (profile.collectors_data || {})[key] as T | undefined
const num = (value: unknown): number | null => (typeof value === 'number' && Number.isFinite(value) ? value : null)
const ms = (digits: number) => (value: number) => `${value.toFixed(digits)} ms`
const count = (value: number) => String(value)

export const METRICS: MetricDef[] = [
  {
    id: 'request.status', label: 'Status',
    value: p => (data(p, 'request') ? num(p.status) : null),
    format: count,
    className: statusClass,
  },
  {
    id: 'request.duration', label: 'Duration',
    value: p => (data(p, 'request') ? num(p.duration) : null),
    format: ms(2),
    className: durationClass,
  },
  {
    id: 'request.allocations', label: 'Allocations',
    value: p => num(allocatedObjects(p)),
    format: value => `${value.toLocaleString('en')} obj`,
  },
  {
    id: 'db.queries', label: 'SQL queries',
    value: p => num(data<DatabaseData>(p, 'database')?.total_queries),
    format: count,
  },
  {
    id: 'db.duration', label: 'SQL time',
    value: p => num(data<DatabaseData>(p, 'database')?.total_duration),
    format: ms(1),
  },
  {
    id: 'db.slow', label: 'Slow queries',
    value: p => num(data<DatabaseData>(p, 'database')?.slow_queries),
    format: count,
    className: value => (value > 0 ? 'profiler-text--error' : 'profiler-text--success'),
  },
  {
    id: 'ajax.count', label: 'XHR',
    value: p => num(data<AjaxData>(p, 'ajax')?.total_requests),
    format: count,
  },
  {
    id: 'ajax.duration', label: 'XHR time',
    value: p => num(data<AjaxData>(p, 'ajax')?.total_duration),
    format: ms(1),
  },
  {
    id: 'events.count', label: 'Events',
    value: p => num(data<PerformanceData>(p, 'performance')?.total_events),
    format: count,
  },
  {
    id: 'views.count', label: 'Views',
    value: p => num(data<ViewData>(p, 'view')?.total_views),
    format: count,
  },
  {
    id: 'cache.hit_rate', label: 'Cache hit rate',
    value: p => num(data<CacheData>(p, 'cache')?.hit_rate),
    format: value => `${value}%`,
    className: value => (value > 80 ? 'profiler-text--success' : 'profiler-text--warning'),
  },
  {
    id: 'http.count', label: 'HTTP out',
    value: p => num(data<HttpData>(p, 'http')?.total_requests),
    format: count,
  },
  {
    id: 'http.duration', label: 'HTTP out time',
    value: p => num(data<HttpData>(p, 'http')?.total_duration),
    format: ms(1),
  },
  {
    id: 'logs.count', label: 'Logs',
    value: p => num(data<LogData>(p, 'logs')?.count),
    format: count,
    className: (_value, p) => {
      const logs = data<LogData>(p, 'logs')
      return (logs?.errors ?? 0) > 0 ? 'profiler-text--error' : (logs?.warnings ?? 0) > 0 ? 'profiler-text--warning' : ''
    },
  },
  {
    id: 'jobs.count', label: 'Jobs',
    value: p => ((p.child_jobs ?? []).length > 0 ? p.child_jobs!.length : null),
    format: count,
  },
]

const BY_ID = new Map(METRICS.map(metric => [metric.id, metric]))

export function findMetric(id: string): MetricDef | undefined {
  return BY_ID.get(id)
}

export interface MetricReading {
  text: string
  className: string
  absent: boolean
}

// What a pin of this metric shows for the profile: the formatted value, or a dash when the
// profile does not carry it (or when the metric id is unknown, for instance after a downgrade).
export function readMetric(metric: MetricDef | undefined, profile: Profile): MetricReading {
  if (!metric) return { text: '-', className: '', absent: true }
  let value: number | null = null
  try { value = metric.value(profile) } catch { value = null }
  if (value === null) return { text: '-', className: '', absent: true }
  return { text: metric.format(value), className: metric.className?.(value, profile) ?? '', absent: false }
}
