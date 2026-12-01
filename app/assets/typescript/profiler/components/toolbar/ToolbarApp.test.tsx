import { cleanup, render } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ToolbarApp } from './ToolbarApp'
import { envAnswer, injectPins, makeProfile } from '../../pins/testing'

const api = vi.hoisted(() => ({
  getEnvVars: vi.fn(),
  updateEnvVar: vi.fn(),
  resetEnvVar: vi.fn(),
}))
vi.mock('../../generated/api', () => api)

function mount() {
  return render(<ToolbarApp profile={makeProfile('write')} token="t" />)
}

beforeEach(() => {
  localStorage.clear()
  api.getEnvVars.mockReset().mockResolvedValue(envAnswer())
})
afterEach(() => {
  cleanup()
  delete window.__PROFILER_PIN_ADAPTER__
})

// The pin zone has to be a sibling of the row of items: that is what lets it drop to a row of its own
// when the width runs short, while the items never wrap.
describe('ToolbarApp layout', () => {
  it('keeps every item and link in one row, and the pin zone next to that row', () => {
    injectPins([{ kind: 'metric', id: 'db.queries' }])
    const { container } = mount()
    const bar = container.querySelector('.profiler-toolbar-container')!
    const main = bar.querySelector(':scope > .profiler-toolbar-main')!
    const pinbar = bar.querySelector(':scope > .profiler-pinbar')!

    expect(main.querySelectorAll('.profiler-toolbar-item').length).toBeGreaterThanOrEqual(4)
    expect(main.querySelector('a[href="/_profiler/health"]')).not.toBeNull()
    expect(main.querySelector('.profiler-toolbar-logo')).not.toBeNull()
    expect(main.querySelector('.profiler-pinbar')).toBeNull()
    expect(pinbar.previousElementSibling).toBe(main)
    expect(Array.from(bar.children)).toEqual([main, pinbar])
  })

  it('puts the pins after the items in the tab order', () => {
    injectPins([{ kind: 'metric', id: 'db.queries' }])
    const { container } = mount()
    const focusable = Array.from(container.querySelectorAll<HTMLElement>('a[href], button'))
    const lastLink = focusable.filter(el => el.closest('.profiler-toolbar-main')).pop()!
    const firstPinControl = focusable.find(el => el.closest('.profiler-pinbar'))!

    expect(lastLink).toBeDefined()
    expect(firstPinControl).toBeDefined()
    expect(focusable.indexOf(firstPinControl)).toBeGreaterThan(focusable.indexOf(lastLink))
  })

  it('adds no pin zone, and nothing else, to a bar without a pin', () => {
    injectPins([])
    const { container } = mount()
    const bar = container.querySelector('.profiler-toolbar-container')!

    expect(container.querySelector('.profiler-pinbar')).toBeNull()
    expect(Array.from(bar.children).map(el => el.className)).toEqual(['profiler-toolbar-main'])
    expect(bar.className).toBe('profiler-toolbar-container')
    expect(bar.getAttribute('style')).toBeNull()
  })
})
