import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PinButton } from '../../../pins/PinButton'
import { PinsProvider, usePinsContext } from '../../../pins/PinsContext'
import { envAnswer, injectPins, makeProfile } from '../../../pins/testing'
import { DatabasePanel } from './DatabasePanel'
import { EnvPanel, ENV_PANEL_ROWS } from './EnvPanel'

const api = vi.hoisted(() => ({ getEnvVars: vi.fn(), updateEnvVar: vi.fn(), resetEnvVar: vi.fn() }))
vi.mock('../../../generated/api', () => api)

const dbData = { total_queries: 3, total_duration: 4.2, slow_queries: 1, cached_queries: 0, queries: [] } as any
const envData = { editor: 'write', total: 3, variables: {} } as any

function PinsProbe() {
  const { pins } = usePinsContext()
  return <output data-testid="pins">{JSON.stringify(pins)}</output>
}

// The panels live inside the anchor of a toolbar item: a click that is not stopped would
// follow it. The anchor counts the clicks that reach it and whether they were cancelled.
function inAnchor(editor: 'off' | 'read' | 'write', panel: preact.ComponentChildren) {
  const reached = vi.fn()
  const ui = render(
    <PinsProvider profile={makeProfile(editor)}>
      <a href="/_profiler/profiles/t?tab=env" data-testid="anchor" onClick={e => { reached(e.defaultPrevented) }}>{panel}</a>
      <PinsProbe />
    </PinsProvider>
  )
  return { ...ui, reached }
}

const pinsNow = () => JSON.parse(screen.getByTestId('pins').textContent!)

beforeEach(() => {
  localStorage.clear()
  injectPins([])
  api.getEnvVars.mockReset().mockResolvedValue(envAnswer())
})
afterEach(() => {
  cleanup()
  delete window.__PROFILER_PIN_ADAPTER__
})

describe('pin icon in a numeric panel', () => {
  it('pins and unpins the metric of its row without following the anchor', () => {
    const { reached } = inAnchor('write', <DatabasePanel dbData={dbData} />)
    const pin = screen.getByRole('button', { name: 'Pin SQL queries' })
    expect(pin.getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(pin)
    expect(pinsNow()).toEqual([{ kind: 'metric', id: 'db.queries' }])
    expect(screen.getByRole('button', { name: 'Unpin SQL queries' }).getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(screen.getByRole('button', { name: 'Unpin SQL queries' }))
    expect(pinsNow()).toEqual([])
    expect(reached).not.toHaveBeenCalled()
  })

  it('shows the current value on the row, and exactly the pinnable rows of the panel', () => {
    inAnchor('write', <DatabasePanel dbData={dbData} />)
    expect(screen.getByText('SQL queries').parentElement!.querySelector('strong')!.textContent).toBe('3')
    expect(screen.getByText('Slow queries').parentElement!.querySelector('strong')!.textContent).toBe('1')
    const labels = screen.getAllByRole('button', { name: /^Pin / }).map(b => b.getAttribute('aria-label'))
    expect(labels).toEqual(['Pin SQL queries', 'Pin SQL time', 'Pin Slow queries'])
  })

  it('is absent when env_editor is off', () => {
    inAnchor('off', <DatabasePanel dbData={dbData} />)
    expect(screen.queryByRole('button', { name: /Pin/ })).toBeNull()
  })

  it('is absent without the pins context (panel on its own)', () => {
    render(<DatabasePanel dbData={dbData} />)
    expect(screen.queryByRole('button', { name: /Pin/ })).toBeNull()
  })
})

describe('pin icon inside a link', () => {
  const full = Array.from({ length: 24 }, (_, i) => ({ kind: 'metric' as const, id: `m${i}` }))

  function pinInAnchor() {
    const reached = vi.fn()
    render(
      <PinsProvider profile={makeProfile('write')}>
        <a href="/x" onClick={() => reached('click')} onAuxClick={() => reached('auxclick')}>
          <PinButton pin={{ kind: 'metric', id: 'db.queries' }} label="SQL queries" />
        </a>
        <PinsProbe />
      </PinsProvider>
    )
    return { reached, button: screen.getByRole('button', { name: 'Pin SQL queries' }) }
  }

  it('at the cap: aria-disabled, out of the tab order, and the click is swallowed', () => {
    injectPins(full)
    const { reached, button } = pinInAnchor()
    expect(button.hasAttribute('disabled')).toBe(false)
    expect(button.getAttribute('aria-disabled')).toBe('true')
    expect(button.getAttribute('tabindex')).toBe('-1')
    const click = new MouseEvent('click', { bubbles: true, cancelable: true })
    button.dispatchEvent(click)
    expect(click.defaultPrevented).toBe(true)
    expect(reached).not.toHaveBeenCalled()
    expect(pinsNow()).toHaveLength(24)
  })

  it('a middle click is cancelled and does not reach the link', () => {
    injectPins([])
    const { reached, button } = pinInAnchor()
    const aux = new MouseEvent('auxclick', { bubbles: true, cancelable: true, button: 1 })
    button.dispatchEvent(aux)
    expect(aux.defaultPrevented).toBe(true)
    expect(reached).not.toHaveBeenCalled()
    expect(pinsNow()).toEqual([])
  })
})

describe('Env panel', () => {
  const many = Object.fromEntries(Array.from({ length: 120 }, (_, i) => [`VAR_${String(i).padStart(3, '0')}`, `v${i}`]))

  function Opener() {
    const { env } = usePinsContext()
    return <button type="button" onClick={() => { env?.refresh() }}>open</button>
  }

  async function openPanel(variables: Record<string, string>) {
    api.getEnvVars.mockResolvedValue(envAnswer({ variables, writable: [] }))
    const reached = vi.fn()
    const ui = render(
      <PinsProvider profile={makeProfile('write')}>
        <a href="/x" onClick={e => reached(e.defaultPrevented)}><EnvPanel envData={envData} /></a>
        <Opener /><PinsProbe />
      </PinsProvider>
    )
    fireEvent.click(screen.getByText('open'))
    await waitFor(() => expect(api.getEnvVars).toHaveBeenCalled())
    return { ...ui, reached }
  }

  it('lists the variables once loaded, capped, with the number left', async () => {
    await openPanel(many)
    await screen.findByText('VAR_000')
    expect(document.querySelectorAll('.profiler-pin-envvalue')).toHaveLength(ENV_PANEL_ROWS)
    expect(screen.getByText(`${120 - ENV_PANEL_ROWS} more, refine the filter`)).toBeTruthy()
  })

  it('filters by name, case insensitive', async () => {
    await openPanel(many)
    await screen.findByText('VAR_000')
    fireEvent.input(screen.getByLabelText('Filter variables by name'), { target: { value: 'var_11' } })
    expect(document.querySelectorAll('.profiler-pin-envvalue')).toHaveLength(10)
    expect(screen.queryByText(/refine the filter/)).toBeNull()
  })

  it('does not load anything while no one asks (no request per render)', () => {
    inAnchor('write', <EnvPanel envData={envData} />)
    expect(api.getEnvVars).not.toHaveBeenCalled()
  })

  it('typing or clicking in the filter does not navigate nor reach the page shortcuts', async () => {
    const { reached } = await openPanel({ A: '1' })
    await screen.findByText('A')
    const onPage = vi.fn()
    document.addEventListener('keydown', onPage)
    const filter = screen.getByLabelText('Filter variables by name')
    fireEvent.keyDown(filter, { key: 'a' })
    fireEvent.keyDown(filter, { key: 'Enter' })
    expect(onPage).not.toHaveBeenCalled()
    document.removeEventListener('keydown', onPage)
    const click = new MouseEvent('click', { bubbles: true, cancelable: true })
    filter.dispatchEvent(click)
    expect(click.defaultPrevented).toBe(true)
    expect(reached).not.toHaveBeenCalled()
  })

  it('a middle click, a press or a drag in the filter stay in the filter', async () => {
    const { reached } = await openPanel({ A: '1' })
    await screen.findByText('A')
    const onPage = vi.fn()
    const types = ['mousedown', 'pointerdown', 'auxclick']
    types.forEach(t => document.addEventListener(t, onPage))
    const filter = screen.getByLabelText('Filter variables by name')
    const aux = new MouseEvent('auxclick', { bubbles: true, cancelable: true, button: 1 })
    filter.dispatchEvent(aux)
    filter.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }))
    filter.dispatchEvent(new MouseEvent('pointerdown', { bubbles: true, cancelable: true }))
    const drag = new Event('dragstart', { bubbles: true, cancelable: true })
    filter.dispatchEvent(drag)
    types.forEach(t => document.removeEventListener(t, onPage))
    expect(aux.defaultPrevented).toBe(true)
    expect(drag.defaultPrevented).toBe(true)
    expect(onPage).not.toHaveBeenCalled()
    expect(reached).not.toHaveBeenCalled()
  })

  it('the pin icon of a row pins the variable without navigating', async () => {
    const { reached } = await openPanel({ A: '1', B: '2' })
    await screen.findByText('A')
    fireEvent.click(screen.getByRole('button', { name: 'Pin B' }))
    expect(pinsNow()).toEqual([{ kind: 'env', name: 'B' }])
    expect(screen.getByRole('button', { name: 'Unpin B' })).toBeTruthy()
    expect(reached).not.toHaveBeenCalled()
  })

  it('shows no value and no pin icon when env_editor is off', async () => {
    api.getEnvVars.mockRejectedValue(Object.assign(new Error('x'), { status: 403, data: { editor: 'off' } }))
    render(
      <PinsProvider profile={makeProfile(undefined)}>
        <EnvPanel envData={{ ...envData, editor: 'off' }} />
      </PinsProvider>
    )
    expect(document.querySelector('.profiler-pin-filter')).toBeNull()
    expect(screen.queryByRole('button')).toBeNull()
    expect(screen.getByText('disabled')).toBeTruthy()
  })
})
