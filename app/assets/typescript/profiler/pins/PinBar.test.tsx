import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PinBar } from './PinBar'
import { PinsProvider, usePinsContext } from './PinsContext'
import { ENV_GRACE_MS } from './useEnvVars'
import { envAnswer, injectPins, makeProfile } from './testing'

const api = vi.hoisted(() => ({
  getEnvVars: vi.fn(),
  updateEnvVar: vi.fn(),
  resetEnvVar: vi.fn(),
}))
vi.mock('../generated/api', () => api)

const refusal = (status: number, data: Record<string, unknown>) => Object.assign(new Error('refused'), { status, data })

function mount(editor: 'off' | 'read' | 'write' | undefined = 'write') {
  return render(<PinsProvider profile={makeProfile(editor)}><PinBar /></PinsProvider>)
}

beforeEach(() => {
  localStorage.clear()
  api.getEnvVars.mockReset().mockResolvedValue(envAnswer())
  api.updateEnvVar.mockReset().mockResolvedValue({})
  api.resetEnvVar.mockReset().mockResolvedValue({})
})
afterEach(() => {
  cleanup()
  delete window.__PROFILER_PIN_ADAPTER__
})

describe('PinBar visibility', () => {
  it('renders nothing without a pin', async () => {
    injectPins([])
    const { container } = mount()
    expect(container.querySelector('.profiler-pinbar')).toBeNull()
  })

  it('hides every pin and asks nothing when the profile recorded editor off', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }, { kind: 'metric', id: 'db.queries' }])
    const { container } = mount('off')
    await Promise.resolve()
    expect(container.querySelector('.profiler-pinbar')).toBeNull()
    expect(container.textContent).not.toContain('abc')
    expect(api.getEnvVars).not.toHaveBeenCalled()
  })

  it('hides every pin once the route answers 403 off, and does not ask again', async () => {
    api.getEnvVars.mockRejectedValue(refusal(403, { error: 'off', editor: 'off' }))
    injectPins([{ kind: 'env', name: 'PLAIN' }, { kind: 'metric', id: 'db.queries' }])
    const { container } = mount()
    await waitFor(() => expect(container.querySelector('.profiler-pinbar')).toBeNull())
    window.dispatchEvent(new Event('focus'))
    await Promise.resolve()
    expect(api.getEnvVars).toHaveBeenCalledTimes(1)
  })

  it('shows the pins in the order they were added', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }, { kind: 'metric', id: 'db.queries' }, { kind: 'env', name: 'FLAG' }])
    const { container } = mount()
    await screen.findByText('abc')
    const labels = [...container.querySelectorAll('.profiler-pin-label')].map(n => n.textContent)
    expect(labels).toEqual(['PLAIN', 'SQL queries', 'FLAG'])
  })

  it('shows a discreet loading state, then an error mark, without throwing', async () => {
    let fail!: (e: Error) => void
    api.getEnvVars.mockReturnValue(new Promise((_, reject) => { fail = reject }))
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    const { container } = mount()
    expect(container.querySelector('.profiler-pin-value')!.textContent).toBe('…')
    fail(new Error('network'))
    await waitFor(() => expect(container.querySelector('.profiler-pin-value')!.textContent).toBe('?'))
  })
})

describe('numeric pins', () => {
  it('show the value of the current profile', () => {
    injectPins([{ kind: 'metric', id: 'db.queries' }, { kind: 'metric', id: 'db.slow' }])
    const { container } = mount()
    const values = [...container.querySelectorAll('.profiler-pin-value')].map(n => n.textContent)
    expect(values).toEqual(['3', '1'])
  })

  it('are greyed with a dash when the profile does not carry them', () => {
    injectPins([{ kind: 'metric', id: 'cache.hit_rate' }])
    const { container } = mount()
    const chip = container.querySelector('.profiler-pin')!
    expect(chip.classList.contains('is-absent')).toBe(true)
    expect(chip.querySelector('.profiler-pin-value')!.textContent).toBe('-')
  })

  it('are removed from the chip', () => {
    injectPins([{ kind: 'metric', id: 'db.queries' }])
    const { container } = mount()
    fireEvent.click(screen.getByRole('button', { name: 'Unpin SQL queries' }))
    expect(container.querySelector('.profiler-pinbar')).toBeNull()
  })

  it('stay in write mode off the Env route: no env request without an env pin', () => {
    injectPins([{ kind: 'metric', id: 'db.queries' }])
    mount()
    expect(api.getEnvVars).not.toHaveBeenCalled()
  })
})

describe('environment pins by mode', () => {
  beforeEach(() => injectPins([{ kind: 'env', name: 'PLAIN' }]))

  it('read: shows the value, offers no edit and no reset', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ editor: 'read', writable: [], overrides: { PLAIN: { value: 'abc', original: 'orig' } } }))
    const { container } = mount('read')
    await screen.findByText('abc')
    expect(screen.queryByRole('button', { name: 'Edit PLAIN' })).toBeNull()
    expect(screen.queryByRole('button', { name: /Reset PLAIN/ })).toBeNull()
    expect(container.textContent).toContain('overridden')
    expect(screen.getByRole('button', { name: 'Unpin PLAIN' })).toBeTruthy()
  })

  it('write: the value opens a field', async () => {
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    expect((screen.getByLabelText('New value of PLAIN') as HTMLInputElement).value).toBe('abc')
  })

  it('write but outside writable: read only with a tooltip', async () => {
    injectPins([{ kind: 'env', name: 'LOCKED' }])
    const { container } = mount()
    await screen.findByText('x')
    expect(screen.queryByRole('button', { name: 'Edit LOCKED' })).toBeNull()
    expect(container.querySelector('.profiler-pin')!.getAttribute('title')).toContain('read only')
  })

  it('hidden value: shown as is and not editable', async () => {
    injectPins([{ kind: 'env', name: 'SECRET' }])
    const { container } = mount()
    await screen.findByText('[FILTERED]')
    expect(screen.queryByRole('button', { name: 'Edit SECRET' })).toBeNull()
    expect(container.querySelector('.profiler-pin')!.getAttribute('title')).toContain('hidden')
  })

  it('undefined variable: greyed "not set"', async () => {
    injectPins([{ kind: 'env', name: 'GONE' }])
    const { container } = mount()
    await screen.findByText('not set')
    expect(container.querySelector('.profiler-pin')!.classList.contains('is-absent')).toBe(true)
  })
})

describe('editing in place', () => {
  beforeEach(() => injectPins([{ kind: 'env', name: 'PLAIN' }]))

  it('Enter applies without confirmation, then shows the value the server holds', async () => {
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN')
    fireEvent.input(field, { target: { value: 'xyz' } })
    api.getEnvVars.mockResolvedValue(envAnswer({ variables: { PLAIN: 'xyz' } }))
    fireEvent.keyDown(field, { key: 'Enter' })
    await screen.findByText('xyz')
    expect(api.updateEnvVar).toHaveBeenCalledWith({ key: 'PLAIN', value: 'xyz' })
    expect(screen.queryByLabelText('New value of PLAIN')).toBeNull()
  })

  it('does not show the new value before the answer', async () => {
    let finish!: (v: unknown) => void
    api.updateEnvVar.mockReturnValue(new Promise(r => { finish = r }))
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN') as HTMLInputElement
    fireEvent.input(field, { target: { value: 'xyz' } })
    fireEvent.keyDown(field, { key: 'Enter' })
    expect(screen.queryByText('xyz')).toBeNull()
    finish({})
  })

  it('Escape cancels without a request', async () => {
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN')
    fireEvent.input(field, { target: { value: 'xyz' } })
    fireEvent.keyDown(field, { key: 'Escape' })
    expect(api.updateEnvVar).not.toHaveBeenCalled()
    expect(screen.getByText('abc')).toBeTruthy()
  })

  it('an unchanged value sends nothing', async () => {
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    fireEvent.keyDown(screen.getByLabelText('New value of PLAIN'), { key: 'Enter' })
    expect(api.updateEnvVar).not.toHaveBeenCalled()
  })

  it('an empty value is refused here: it would delete the variable', async () => {
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN')
    fireEvent.input(field, { target: { value: '' } })
    fireEvent.keyDown(field, { key: 'Enter' })
    expect(api.updateEnvVar).not.toHaveBeenCalled()
    expect((await screen.findByRole('alert')).textContent).toContain('Empty value')
  })

  it.each([
    [403, { error: 'Writing is refused', editor: 'read' }, 'Writing is refused'],
    [422, { error: 'Key not allowed' }, 'Key not allowed'],
  ])('a %i keeps the original value and says why', async (status, data, message) => {
    api.updateEnvVar.mockRejectedValue(refusal(status, data))
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN')
    fireEvent.input(field, { target: { value: 'xyz' } })
    fireEvent.keyDown(field, { key: 'Enter' })
    expect((await screen.findByRole('alert')).textContent).toBe(message)
    fireEvent.keyDown(field, { key: 'Escape' })
    expect(screen.getByText('abc')).toBeTruthy()
    expect(screen.queryByText('xyz')).toBeNull()
  })

  it('a network error keeps the original value and says so', async () => {
    api.updateEnvVar.mockRejectedValue(new TypeError('Failed to fetch'))
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN')
    fireEvent.input(field, { target: { value: 'xyz' } })
    fireEvent.keyDown(field, { key: 'Enter' })
    expect((await screen.findByRole('alert')).textContent).toBe('Network error')
  })

  it('a refusal that names editor off hides the pins', async () => {
    api.updateEnvVar.mockRejectedValue(refusal(403, { error: 'off', editor: 'off' }))
    const { container } = mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN')
    fireEvent.input(field, { target: { value: 'xyz' } })
    fireEvent.keyDown(field, { key: 'Enter' })
    await waitFor(() => expect(container.querySelector('.profiler-pinbar')).toBeNull())
  })
})

describe('switch for true and false', () => {
  it('flips true to false at once', async () => {
    injectPins([{ kind: 'env', name: 'FLAG' }])
    mount()
    const toggle = await screen.findByRole('switch', { name: 'FLAG' })
    expect(toggle.getAttribute('aria-checked')).toBe('true')
    fireEvent.click(toggle)
    await waitFor(() => expect(api.updateEnvVar).toHaveBeenCalledWith({ key: 'FLAG', value: 'false' }))
  })

  it('flips false to true', async () => {
    injectPins([{ kind: 'env', name: 'OFF_FLAG' }])
    mount()
    fireEvent.click(await screen.findByRole('switch', { name: 'OFF_FLAG' }))
    await waitFor(() => expect(api.updateEnvVar).toHaveBeenCalledWith({ key: 'OFF_FLAG', value: 'true' }))
  })

  it('guesses nothing else: "True" and "1" are plain text values', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ variables: { A: 'True', B: '1' }, writable: ['A', 'B'] }))
    injectPins([{ kind: 'env', name: 'A' }, { kind: 'env', name: 'B' }])
    mount()
    await screen.findByText('True')
    expect(screen.queryByRole('switch')).toBeNull()
  })

  it('is not offered in read mode', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ editor: 'read', writable: [] }))
    injectPins([{ kind: 'env', name: 'FLAG' }])
    mount('read')
    await screen.findByText('true')
    expect(screen.queryByRole('switch')).toBeNull()
  })

  it('keeps its value when the server refuses', async () => {
    api.updateEnvVar.mockRejectedValue(refusal(422, { error: 'No' }))
    injectPins([{ kind: 'env', name: 'FLAG' }])
    mount()
    fireEvent.click(await screen.findByRole('switch', { name: 'FLAG' }))
    expect((await screen.findByRole('alert')).textContent).toBe('No')
    expect(screen.getByRole('switch', { name: 'FLAG' }).getAttribute('aria-checked')).toBe('true')
  })
})

describe('overridden variables', () => {
  const overridden = { PLAIN: { value: 'abc', original: 'orig' } }

  it('are marked and go back to the original in one click', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ overrides: overridden }))
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    const { container } = mount()
    await screen.findByText('abc')
    expect(container.textContent).toContain('overridden')
    api.getEnvVars.mockResolvedValue(envAnswer({ variables: { PLAIN: 'orig' } }))
    fireEvent.click(screen.getByRole('button', { name: 'Reset PLAIN to its original value' }))
    await screen.findByText('orig')
    expect(api.resetEnvVar).toHaveBeenCalledWith({ key: 'PLAIN' })
    expect(container.textContent).not.toContain('overridden')
  })

  it('show the error and keep the value when the reset fails', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ overrides: overridden }))
    api.resetEnvVar.mockRejectedValue(refusal(403, { error: 'Nope', editor: 'read' }))
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    mount()
    await screen.findByText('abc')
    fireEvent.click(screen.getByRole('button', { name: 'Reset PLAIN to its original value' }))
    expect((await screen.findByRole('alert')).textContent).toBe('Nope')
  })
})

describe('removal and refresh', () => {
  it('removes an env pin from its chip', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    const { container } = mount()
    await screen.findByText('abc')
    fireEvent.click(screen.getByRole('button', { name: 'Unpin PLAIN' }))
    expect(container.querySelector('.profiler-pinbar')).toBeNull()
  })

  it('refreshes at mount and when the window regains focus, and not otherwise', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    mount()
    await screen.findByText('abc')
    expect(api.getEnvVars).toHaveBeenCalledTimes(1)
    window.dispatchEvent(new Event('focus'))
    await waitFor(() => expect(api.getEnvVars).toHaveBeenCalledTimes(2))
  })
})

function deferred<T = unknown>() {
  let resolve!: (v: T) => void
  let reject!: (e: unknown) => void
  const promise = new Promise<T>((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}

async function typeAndEnter(name: string, value: string) {
  fireEvent.click(await screen.findByRole('button', { name: `Edit ${name}` }))
  const field = screen.getByLabelText(`New value of ${name}`) as HTMLInputElement
  fireEvent.input(field, { target: { value } })
  fireEvent.keyDown(field, { key: 'Enter' })
  return field
}

describe('read after a write', () => {
  beforeEach(() => injectPins([{ kind: 'env', name: 'PLAIN' }]))

  it('never settles on the answer of a read that started before the write', async () => {
    mount()
    await screen.findByText('abc')
    const early = deferred()
    api.getEnvVars.mockReturnValueOnce(early.promise)
    window.dispatchEvent(new Event('focus'))
    await waitFor(() => expect(api.getEnvVars).toHaveBeenCalledTimes(2))
    api.getEnvVars.mockResolvedValue(envAnswer({ variables: { PLAIN: 'xyz' } }))
    await typeAndEnter('PLAIN', 'xyz')
    await waitFor(() => expect(api.updateEnvVar).toHaveBeenCalled())
    // The late answer carries a value from before the write.
    early.resolve(envAnswer({ variables: { PLAIN: 'before-write' } }))
    await screen.findByText('xyz')
    expect(screen.queryByText('before-write')).toBeNull()
    expect(api.getEnvVars).toHaveBeenCalledTimes(3)
  })

  it('marks the chip stale when the read after a successful write fails, and offers nothing to edit', async () => {
    const { container } = mount()
    await screen.findByText('abc')
    api.getEnvVars.mockRejectedValue(new TypeError('Failed to fetch'))
    await typeAndEnter('PLAIN', 'xyz')
    await screen.findByRole('button', { name: 'Refresh PLAIN' })
    await waitFor(() => expect(screen.queryByLabelText('New value of PLAIN')).toBeNull())
    expect(container.querySelector('.profiler-pin.is-stale')).not.toBeNull()
    expect(container.querySelector('.profiler-pin')!.getAttribute('title')).toContain('out of date')
    expect(screen.queryByRole('button', { name: 'Edit PLAIN' })).toBeNull()
    expect(screen.queryByRole('button', { name: /Reset PLAIN/ })).toBeNull()
  })

  it('a click on the refresh button reads again and gives back the edit', async () => {
    const { container } = mount()
    await screen.findByText('abc')
    api.getEnvVars.mockRejectedValueOnce(new TypeError('Failed to fetch'))
    await typeAndEnter('PLAIN', 'xyz')
    fireEvent.click(await screen.findByRole('button', { name: 'Refresh PLAIN' }))
    await screen.findByRole('button', { name: 'Edit PLAIN' })
    expect(container.querySelector('.is-stale')).toBeNull()
  })

  it('the next focus of the window also reads again', async () => {
    const { container } = mount()
    await screen.findByText('abc')
    api.getEnvVars.mockRejectedValueOnce(new TypeError('Failed to fetch'))
    await typeAndEnter('PLAIN', 'xyz')
    await waitFor(() => expect(container.querySelector('.is-stale')).not.toBeNull())
    window.dispatchEvent(new Event('focus'))
    await waitFor(() => expect(container.querySelector('.is-stale')).toBeNull())
  })
})

describe('values that contain the mask', () => {
  it('shows a partly hidden value as it comes and does not edit it', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ variables: { URL: 'postgres://u:[FILTERED]@h/db' }, writable: ['URL'] }))
    injectPins([{ kind: 'env', name: 'URL' }])
    const { container } = mount()
    await screen.findByText('postgres://u:[FILTERED]@h/db')
    expect(screen.queryByRole('button', { name: 'Edit URL' })).toBeNull()
    expect(container.querySelector('.profiler-pin')!.getAttribute('title')).toContain('partly hidden')
  })

  it('a normal value stays editable', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    mount()
    expect(await screen.findByRole('button', { name: 'Edit PLAIN' })).toBeTruthy()
  })

  it('never sends a draft that contains the mask', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    mount()
    await typeAndEnter('PLAIN', 'a [FILTERED] b')
    expect((await screen.findByRole('alert')).textContent).toContain('[FILTERED]')
    expect(api.updateEnvVar).not.toHaveBeenCalled()
  })

  it('never sends the exact mask either', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    mount()
    await typeAndEnter('PLAIN', '[FILTERED]')
    await screen.findByRole('alert')
    expect(api.updateEnvVar).not.toHaveBeenCalled()
  })
})

describe('what a 403 means', () => {
  beforeEach(() => injectPins([{ kind: 'env', name: 'PLAIN' }]))

  it('a 403 that does not name editor off is an error, not off, and is asked again later', async () => {
    api.getEnvVars.mockRejectedValueOnce(refusal(403, { error: 'Forbidden origin' }))
    const { container } = mount()
    await waitFor(() => expect(container.querySelector('.profiler-pin-value')!.textContent).toBe('?'))
    expect(container.querySelector('.profiler-pinbar')).not.toBeNull()
    window.dispatchEvent(new Event('focus'))
    await screen.findByText('abc')
  })

  it('off learnt from the route lasts until the displayed profile changes', async () => {
    api.getEnvVars.mockRejectedValueOnce(refusal(403, { error: 'off', editor: 'off' }))
    const ui = mount()
    await waitFor(() => expect(ui.container.querySelector('.profiler-pinbar')).toBeNull())
    ui.rerender(<PinsProvider profile={makeProfile('write', 'next')}><PinBar /></PinsProvider>)
    await screen.findByText('abc')
    expect(api.getEnvVars).toHaveBeenCalledTimes(2)
  })

  it('the editor of the new profile decides again: off hides, then write shows', async () => {
    const ui = mount()
    await screen.findByText('abc')
    ui.rerender(<PinsProvider profile={makeProfile('off', 'other')}><PinBar /></PinsProvider>)
    await waitFor(() => expect(ui.container.querySelector('.profiler-pinbar')).toBeNull())
    ui.rerender(<PinsProvider profile={makeProfile('write', 'third')}><PinBar /></PinsProvider>)
    await screen.findByText('abc')
  })
})

describe('reading when a panel opens', () => {
  function Opener() {
    const { env } = usePinsContext()
    return <button type="button" onClick={() => { env?.ensure() }}>open</button>
  }
  const settle = () => new Promise(r => setTimeout(r, 0))

  it('two close openings make one request', async () => {
    injectPins([])
    render(<PinsProvider profile={makeProfile('write')}><Opener /></PinsProvider>)
    fireEvent.click(screen.getByText('open'))
    await waitFor(() => expect(api.getEnvVars).toHaveBeenCalledTimes(1))
    await settle()
    fireEvent.click(screen.getByText('open'))
    fireEvent.click(screen.getByText('open'))
    await settle()
    expect(api.getEnvVars).toHaveBeenCalledTimes(1)
  })

  it('an opening after the grace delay reads again', async () => {
    injectPins([])
    render(<PinsProvider profile={makeProfile('write')}><Opener /></PinsProvider>)
    fireEvent.click(screen.getByText('open'))
    await waitFor(() => expect(api.getEnvVars).toHaveBeenCalledTimes(1))
    await settle()
    const later = Date.now() + ENV_GRACE_MS + 1
    const now = vi.spyOn(Date, 'now').mockReturnValue(later)
    fireEvent.click(screen.getByText('open'))
    await waitFor(() => expect(api.getEnvVars).toHaveBeenCalledTimes(2))
    now.mockRestore()
  })
})

describe('focus', () => {
  beforeEach(() => injectPins([{ kind: 'env', name: 'PLAIN' }]))

  it('goes back to the field after a refusal, and the error goes away on blur', async () => {
    const pending = deferred()
    api.updateEnvVar.mockReturnValue(pending.promise)
    mount()
    const field = await typeAndEnter('PLAIN', 'xyz')
    await waitFor(() => expect(field.readOnly).toBe(true))
    field.blur()
    expect(document.activeElement).not.toBe(field)
    pending.reject(refusal(422, { error: 'Key not allowed' }))
    await screen.findByRole('alert')
    await waitFor(() => expect(document.activeElement).toBe(field))
    field.blur()
    await waitFor(() => expect(screen.queryByRole('alert')).toBeNull())
  })

  it('goes back to the value button after Escape', async () => {
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    fireEvent.keyDown(screen.getByLabelText('New value of PLAIN'), { key: 'Escape' })
    await waitFor(() => expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Edit PLAIN' })))
  })

  it('goes back to the value button after an Enter that went through', async () => {
    mount()
    await typeAndEnter('PLAIN', 'xyz')
    await waitFor(() => expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Edit PLAIN' })))
  })

  it('stays on the switch after a refusal', async () => {
    api.updateEnvVar.mockRejectedValue(refusal(422, { error: 'No' }))
    injectPins([{ kind: 'env', name: 'FLAG' }])
    mount()
    fireEvent.click(await screen.findByRole('switch', { name: 'FLAG' }))
    await screen.findByRole('alert')
    await waitFor(() => expect(document.activeElement).toBe(screen.getByRole('switch', { name: 'FLAG' })))
  })
})

describe('events that start in the chip field', () => {
  it('a press, a middle click or a drag do not leave the field', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    mount()
    fireEvent.click(await screen.findByRole('button', { name: 'Edit PLAIN' }))
    const field = screen.getByLabelText('New value of PLAIN')
    const onPage = vi.fn()
    const types = ['mousedown', 'pointerdown', 'auxclick']
    types.forEach(t => document.addEventListener(t, onPage))
    const aux = new MouseEvent('auxclick', { bubbles: true, cancelable: true, button: 1 })
    field.dispatchEvent(aux)
    field.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }))
    field.dispatchEvent(new MouseEvent('pointerdown', { bubbles: true, cancelable: true }))
    const drag = new Event('dragstart', { bubbles: true, cancelable: true })
    field.dispatchEvent(drag)
    types.forEach(t => document.removeEventListener(t, onPage))
    expect(aux.defaultPrevented).toBe(true)
    expect(drag.defaultPrevented).toBe(true)
    expect(onPage).not.toHaveBeenCalled()
  })
})

describe('flat pin zone', () => {
  it('titles the zone, and ends it with a link to the Env tab of the profile', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }, { kind: 'metric', id: 'db.queries' }])
    const { container } = mount()
    await screen.findByText('abc')
    const group = container.querySelector('.profiler-pinbar')!
    expect(group.firstElementChild!.textContent).toBe('Pins')
    // The title is decoration: the group has its own accessible name.
    expect(group.firstElementChild!.getAttribute('aria-hidden')).toBe('true')
    const add = group.lastElementChild as HTMLAnchorElement
    expect(add.tagName).toBe('A')
    expect(add.textContent).toBe('+ pin')
    expect(add.getAttribute('href')).toBe('/_profiler/profiles/t?tab=env')
  })

  it('keeps the actions in the pin and in the tab order: only the style folds them away', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ overrides: { PLAIN: { value: 'abc', original: 'orig' } } }))
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    const { container } = mount()
    await screen.findByText('abc')
    const pin = container.querySelector('.profiler-pin')!
    for (const name of ['Reset PLAIN to its original value', 'Unpin PLAIN']) {
      const button = screen.getByRole('button', { name }) as HTMLButtonElement
      expect(pin.contains(button)).toBe(true)
      expect(button.tabIndex).toBe(0)
      expect(button.disabled).toBe(false)
    }
  })

  it('says overridden to screen readers with no visible badge, and ties it to the value control', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ overrides: { PLAIN: { value: 'abc', original: 'orig' } } }))
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    const { container } = mount()
    const edit = await screen.findByRole('button', { name: 'Edit PLAIN' })
    expect(container.querySelector('.profiler-pin-badge')).toBeNull()
    expect(container.querySelector('.profiler-pin-dot')!.getAttribute('aria-hidden')).toBe('true')
    const hidden = container.querySelector('.profiler-pin-sr')!
    expect(hidden.textContent).toBe('overridden')
    expect(edit.getAttribute('aria-describedby')).toBe(hidden.id)
  })

  it('has no override text nor dot for a variable that was not overridden', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    const { container } = mount()
    await screen.findByText('abc')
    expect(container.querySelector('.profiler-pin-sr')).toBeNull()
    expect(container.querySelector('.profiler-pin-dot')).toBeNull()
  })

  it('tags a value it cannot change as read only, in read mode and for a name outside the allow list', async () => {
    api.getEnvVars.mockResolvedValue(envAnswer({ editor: 'read', writable: [] }))
    injectPins([{ kind: 'env', name: 'PLAIN' }])
    const read = mount('read')
    await screen.findByText('abc')
    expect(read.container.querySelector('.profiler-pin-tag')!.textContent).toBe('read only')
    cleanup()

    api.getEnvVars.mockResolvedValue(envAnswer())
    injectPins([{ kind: 'env', name: 'LOCKED' }])
    const locked = mount()
    await screen.findByText('x')
    expect(locked.container.querySelector('.profiler-pin-tag')!.textContent).toBe('read only')
  })

  it('does not tag an editable value, a metric, or a variable that is not set', async () => {
    injectPins([{ kind: 'env', name: 'PLAIN' }, { kind: 'metric', id: 'db.queries' }, { kind: 'env', name: 'MISSING' }])
    const { container } = mount()
    await screen.findByText('not set')
    expect(container.querySelector('.profiler-pin-tag')).toBeNull()
  })

  it('puts the error message inside the pin that failed, as an alert', async () => {
    api.updateEnvVar.mockRejectedValue(refusal(422, { error: 'Refused' }))
    injectPins([{ kind: 'env', name: 'FLAG' }])
    const { container } = mount()
    fireEvent.click(await screen.findByRole('switch', { name: 'FLAG' }))
    const alert = await screen.findByRole('alert')
    const pin = container.querySelector('.profiler-pin')!
    expect(pin.classList.contains('has-error')).toBe(true)
    expect(pin.contains(alert)).toBe(true)
    expect(alert.classList.contains('profiler-pin-error')).toBe(true)
  })
})
