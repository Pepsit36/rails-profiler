import { afterEach, describe, expect, it, vi } from 'vitest'
import type { Profile } from './dashboard/types'
import { followBarHeight, syncHandle, toolbarState } from './toolbar-handle'

function profile(over: Record<string, unknown> = {}, collectors: Record<string, unknown> = {}): Profile {
  return { token: 't', status: 200, duration: 12, method: 'GET', path: '/', collectors_data: collectors, ...over } as unknown as Profile
}

describe('toolbarState', () => {
  it('is ok for a fast, successful page with nothing slow', () => {
    expect(toolbarState(profile({}, { database: { slow_queries: 0 } }))).toBe('ok')
  })

  it('is ok for a redirect: only 4xx and 5xx fail', () => {
    expect(toolbarState(profile({ status: 302 }))).toBe('ok')
  })

  it.each([400, 404, 500])('is error when the page answered %i', status => {
    expect(toolbarState(profile({ status }))).toBe('error')
  })

  it('is error when an XHR request of the page failed', () => {
    expect(toolbarState(profile({}, { ajax: { requests: [{ status: 200 }, { status: 503 }] } }))).toBe('error')
    expect(toolbarState(profile({}, { ajax: { requests: [{ status: 200 }] } }))).toBe('ok')
  })

  it('is error when a job the request started failed', () => {
    expect(toolbarState(profile({ child_jobs: [{ status: 'completed' }, { status: 'failed' }] }))).toBe('error')
    expect(toolbarState(profile({ child_jobs: [{ status: 'running' }] }))).toBe('ok')
  })

  it('is warning when the page is slow by the bar threshold, or ran slow queries', () => {
    expect(toolbarState(profile({ duration: 499 }))).toBe('ok')
    expect(toolbarState(profile({ duration: 500 }))).toBe('warning')
    expect(toolbarState(profile({}, { database: { slow_queries: 2 } }))).toBe('warning')
  })

  it('puts error before warning', () => {
    expect(toolbarState(profile({ status: 500, duration: 900 }, { database: { slow_queries: 2 } }))).toBe('error')
  })
})

describe('syncHandle', () => {
  const button = () => document.createElement('button')

  it('describes the open bar: collapse, expanded, no dot state yet', () => {
    const el = button()
    syncHandle(el, false, null)
    expect(el.getAttribute('aria-label')).toBe('Collapse the bar')
    expect(el.getAttribute('aria-expanded')).toBe('true')
    expect(el.dataset.collapsed).toBe('false')
    expect(el.dataset.state).toBeUndefined()
  })

  it('describes the tab: open, collapsed, with the status in its name', () => {
    const el = button()
    syncHandle(el, true, 'ok')
    expect(el.getAttribute('aria-label')).toBe('Open the bar')
    expect(el.getAttribute('aria-expanded')).toBe('false')
    expect(el.dataset.collapsed).toBe('true')
    expect(el.dataset.state).toBe('ok')
    syncHandle(el, true, 'error')
    expect(el.getAttribute('aria-label')).toBe('Open the bar (errors)')
    expect(el.dataset.state).toBe('error')
    syncHandle(el, true, 'warning')
    expect(el.getAttribute('aria-label')).toBe('Open the bar (slow)')
  })

  it('goes back to the collapse label when the bar opens again', () => {
    const el = button()
    syncHandle(el, true, 'error')
    syncHandle(el, false, 'error')
    expect(el.getAttribute('aria-label')).toBe('Collapse the bar')
    expect(el.getAttribute('aria-expanded')).toBe('true')
  })
})

describe('followBarHeight', () => {
  afterEach(() => vi.unstubAllGlobals())

  it('sets the handle to the height of the bar and follows its resizes, until aborted', () => {
    let height = 77.4
    let notify: () => void = () => {}
    const disconnect = vi.fn()
    vi.stubGlobal('ResizeObserver', class { constructor(cb: () => void) { notify = cb } observe() {} disconnect = disconnect })
    const bar = document.createElement('div')
    bar.getBoundingClientRect = () => ({ height }) as DOMRect
    const toggle = document.createElement('button')
    const controller = new AbortController()
    followBarHeight(bar, toggle, controller.signal)
    expect(toggle.style.getPropertyValue('--pf-bar-h')).toBe('77px')
    height = 120
    notify()
    expect(toggle.style.getPropertyValue('--pf-bar-h')).toBe('120px')
    controller.abort()
    expect(disconnect).toHaveBeenCalled()
  })

  it('leaves the 44px of the stylesheet when the bar has no height yet', () => {
    const bar = document.createElement('div')
    bar.getBoundingClientRect = () => ({ height: 0 }) as DOMRect
    const toggle = document.createElement('button')
    followBarHeight(bar, toggle, new AbortController().signal)
    expect(toggle.style.getPropertyValue('--pf-bar-h')).toBe('')
  })
})
