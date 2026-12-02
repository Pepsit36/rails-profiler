import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('./components/toolbar/ToolbarMount', () => ({ ToolbarMount: () => null }))

// The bundle mounts as soon as it is imported, on the elements of the injected page.
async function loadBundle(collapsed?: boolean) {
  document.body.innerHTML = '<div id="profiler-toolbar" data-token="t"></div><button id="profiler-toolbar-toggle" aria-label="Collapse the bar" aria-expanded="true"></button>'
  localStorage.clear()
  if (collapsed !== undefined) localStorage.setItem('profiler-toolbar-collapsed', String(collapsed))
  vi.resetModules()
  await import('./toolbar-bundle')
  return {
    bar: document.getElementById('profiler-toolbar')!,
    toggle: document.getElementById('profiler-toolbar-toggle')!,
  }
}

const altP = () => document.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyP', altKey: true, cancelable: true }))

beforeEach(() => {
  vi.useFakeTimers()
  vi.stubGlobal('matchMedia', () => ({ matches: false }))
})
afterEach(() => {
  window.__PROFILER_TOOLBAR_TEARDOWN__?.()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  document.body.innerHTML = ''
})

describe('collapse handle', () => {
  it('starts open: collapse label, expanded, not collapsed', async () => {
    const { toggle } = await loadBundle()
    expect(toggle.getAttribute('aria-label')).toBe('Collapse the bar')
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    expect(toggle.dataset.collapsed).toBe('false')
  })

  it('a click collapses the bar, remembers it, and a second click opens it again', async () => {
    const { bar, toggle } = await loadBundle()
    toggle.click()
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(toggle.getAttribute('aria-label')).toBe('Open the bar')
    expect(toggle.dataset.collapsed).toBe('true')
    expect(localStorage.getItem('profiler-toolbar-collapsed')).toBe('true')
    expect(bar.style.transform).toBe('translateX(calc(100% + 44px))')
    toggle.click()
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    expect(toggle.getAttribute('aria-label')).toBe('Collapse the bar')
    expect(localStorage.getItem('profiler-toolbar-collapsed')).toBe('false')
  })

  it('Alt+P does the same as a click', async () => {
    const { toggle } = await loadBundle()
    altP()
    expect(toggle.dataset.collapsed).toBe('true')
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    altP()
    expect(toggle.dataset.collapsed).toBe('false')
  })

  it('ignores P without Alt', async () => {
    const { toggle } = await loadBundle()
    document.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyP' }))
    expect(toggle.dataset.collapsed).toBe('false')
  })

  it('restores the collapsed tab from the storage, and hides the bar when the inline script did not', async () => {
    const { bar, toggle } = await loadBundle(true)
    expect(toggle.dataset.collapsed).toBe('true')
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(toggle.getAttribute('aria-label')).toBe('Open the bar')
    expect(bar.style.transform).toBe('translateX(calc(100% + 44px))')
  })
})

describe('status dot of the tab', () => {
  const report = (state: string) => window.dispatchEvent(new CustomEvent('profiler:toolbar-state', { detail: state }))

  it('sets the state the bar reports, red, orange or green, and says it in the name of the tab', async () => {
    const { toggle } = await loadBundle(true)
    report('error')
    expect(toggle.dataset.state).toBe('error')
    expect(toggle.getAttribute('aria-label')).toBe('Open the bar (errors)')
    report('warning')
    expect(toggle.dataset.state).toBe('warning')
    report('ok')
    expect(toggle.dataset.state).toBe('ok')
    expect(toggle.getAttribute('aria-label')).toBe('Open the bar')
  })

  it('keeps the state across a toggle, and the open bar keeps its plain label', async () => {
    const { toggle } = await loadBundle()
    report('error')
    expect(toggle.getAttribute('aria-label')).toBe('Collapse the bar')
    toggle.click()
    expect(toggle.getAttribute('aria-label')).toBe('Open the bar (errors)')
    expect(toggle.dataset.state).toBe('error')
  })
})
