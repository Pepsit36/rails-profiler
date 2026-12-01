import { describe, expect, it } from 'vitest'
import type { Profile } from '../dashboard/types'
import { METRICS, findMetric, readMetric } from './metrics'

const profile = (collectors: Record<string, unknown>, extra: Record<string, unknown> = {}) =>
  ({ status: 404, duration: 612.345, allocated_objects: 12345, collectors_data: collectors, ...extra }) as unknown as Profile

const full = profile({
  request: {},
  database: { total_queries: 7, total_duration: 12.34, slow_queries: 2 },
  ajax: { total_requests: 3, total_duration: 5.55 },
  performance: { total_events: 9 },
  view: { total_views: 4 },
  cache: { hit_rate: 91 },
  http: { total_requests: 2, total_duration: 80.04 },
  logs: { count: 11, errors: 1, warnings: 0 },
}, { child_jobs: [{ status: 'completed' }, { status: 'failed' }] })

const read = (id: string, p: Profile) => readMetric(findMetric(id), p)

describe('metrics registry', () => {
  it('has unique ids', () => {
    expect(new Set(METRICS.map(m => m.id)).size).toBe(METRICS.length)
  })

  it('formats and classes each value', () => {
    expect(read('request.status', full)).toEqual({ text: '404', className: 'profiler-text--error', absent: false })
    expect(read('request.duration', full)).toEqual({ text: '612.35 ms', className: 'profiler-text--error', absent: false })
    expect(read('request.allocations', full).text).toBe('12,345 obj')
    expect(read('db.queries', full).text).toBe('7')
    expect(read('db.duration', full).text).toBe('12.3 ms')
    expect(read('db.slow', full)).toMatchObject({ text: '2', className: 'profiler-text--error' })
    expect(read('ajax.count', full).text).toBe('3')
    expect(read('ajax.duration', full).text).toBe('5.5 ms')
    expect(read('events.count', full).text).toBe('9')
    expect(read('views.count', full).text).toBe('4')
    expect(read('cache.hit_rate', full)).toMatchObject({ text: '91%', className: 'profiler-text--success' })
    expect(read('http.count', full).text).toBe('2')
    expect(read('http.duration', full).text).toBe('80.0 ms')
    expect(read('logs.count', full)).toMatchObject({ text: '11', className: 'profiler-text--error' })
    expect(read('jobs.count', full).text).toBe('2')
  })

  it('shows a dash for what the profile does not carry', () => {
    const empty = profile({}, { allocated_objects: null, memory: null })
    for (const metric of METRICS) {
      expect(readMetric(metric, empty), metric.id).toEqual({ text: '-', className: '', absent: true })
    }
  })

  it('shows a dash for an unknown id', () => {
    expect(readMetric(findMetric('nope'), full)).toMatchObject({ text: '-', absent: true })
  })

  it('does not throw when the profile data is malformed', () => {
    const odd = profile({ database: 'x', cache: { hit_rate: 'abc' } })
    expect(read('db.queries', odd).absent).toBe(true)
    expect(read('cache.hit_rate', odd).absent).toBe(true)
  })
})
