import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { MAX_PINS, Pin, sanitizePins } from './model'
import { PINS_STORAGE_KEY, PinAdapter, createLocalStorageAdapter, createPinStore, resolvePinAdapter } from './store'

const env = (name: string): Pin => ({ kind: 'env', name })
const metric = (id: string): Pin => ({ kind: 'metric', id })

function memoryAdapter(initial: Pin[] = []) {
  let listener: ((pins: Pin[]) => void) | undefined
  const saved: Pin[][] = []
  const adapter: PinAdapter = {
    load: () => initial,
    save: pins => { saved.push(pins) },
    subscribe: cb => { listener = cb; return () => { listener = undefined } },
  }
  return { adapter, saved, push: (pins: Pin[]) => listener?.(pins), hasListener: () => !!listener }
}

beforeEach(() => localStorage.clear())
afterEach(() => {
  vi.restoreAllMocks()
  delete window.__PROFILER_PIN_ADAPTER__
})

describe('pin store', () => {
  it('keeps pins in the order they were added', () => {
    const store = createPinStore(memoryAdapter().adapter)
    store.add(env('B'))
    store.add(metric('db.queries'))
    store.add(env('A'))
    expect(store.getPins()).toEqual([env('B'), metric('db.queries'), env('A')])
  })

  it('refuses a duplicate', () => {
    const store = createPinStore(memoryAdapter().adapter)
    expect(store.add(env('A'))).toBe(true)
    expect(store.add(env('A'))).toBe(false)
    expect(store.getPins()).toHaveLength(1)
  })

  it('treats an env pin and a metric pin of the same text as different', () => {
    const store = createPinStore(memoryAdapter().adapter)
    store.add(env('x'))
    store.add(metric('x'))
    expect(store.getPins()).toHaveLength(2)
  })

  it('removes a pin and keeps the order of the others', () => {
    const store = createPinStore(memoryAdapter().adapter)
    store.add(env('A')); store.add(env('B')); store.add(env('C'))
    store.remove(env('B'))
    expect(store.getPins()).toEqual([env('A'), env('C')])
  })

  it('toggles', () => {
    const store = createPinStore(memoryAdapter().adapter)
    store.toggle(env('A'))
    expect(store.has(env('A'))).toBe(true)
    store.toggle(env('A'))
    expect(store.has(env('A'))).toBe(false)
  })

  it('stops at the cap', () => {
    const store = createPinStore(memoryAdapter().adapter)
    for (let i = 0; i < MAX_PINS + 5; i++) store.add(env(`V${i}`))
    expect(store.getPins()).toHaveLength(MAX_PINS)
    expect(store.add(env('LATE'))).toBe(false)
  })

  it('saves after every change and notifies listeners', () => {
    const { adapter, saved } = memoryAdapter()
    const store = createPinStore(adapter)
    const listener = vi.fn()
    store.subscribe(listener)
    store.add(env('A'))
    store.remove(env('A'))
    expect(saved).toEqual([[env('A')], []])
    expect(listener).toHaveBeenCalledTimes(2)
  })

  it('does not save or notify for a removal that changes nothing', () => {
    const { adapter, saved } = memoryAdapter()
    const store = createPinStore(adapter)
    store.remove(env('nope'))
    expect(saved).toEqual([])
  })

  it('survives an adapter whose save throws or rejects', async () => {
    const store = createPinStore({ load: () => [], save: () => { throw new Error('boom') } })
    expect(() => store.add(env('A'))).not.toThrow()
    expect(store.getPins()).toEqual([env('A')])
    const rejecting = createPinStore({ load: () => [], save: () => Promise.reject(new Error('no')) })
    rejecting.add(env('A'))
    await Promise.resolve()
    expect(rejecting.getPins()).toHaveLength(1)
  })

  it('survives an adapter whose load throws', () => {
    const store = createPinStore({ load: () => { throw new Error('boom') }, save: () => {} })
    expect(store.getPins()).toEqual([])
  })

  it('loads from an asynchronous adapter, keeping a pin added meanwhile', async () => {
    let resolve!: (pins: Pin[]) => void
    const store = createPinStore({ load: () => new Promise<Pin[]>(r => { resolve = r }), save: () => {} })
    store.add(env('NEW'))
    resolve([env('OLD')])
    await Promise.resolve()
    await Promise.resolve()
    expect(store.getPins()).toEqual([env('OLD'), env('NEW')])
  })

  it('does not bring back a pin removed while an asynchronous load was pending', async () => {
    let resolve!: (pins: Pin[]) => void
    const saves: Pin[][] = []
    const store = createPinStore({ load: () => new Promise<Pin[]>(r => { resolve = r }), save: pins => { saves.push(pins) } })
    store.add(env('GONE'))
    store.remove(env('GONE'))
    resolve([env('GONE'), env('KEPT')])
    await Promise.resolve()
    await Promise.resolve()
    expect(store.getPins()).toEqual([env('KEPT')])
  })

  it('saves nothing before the load answered, then saves the merged list once', async () => {
    let resolve!: (pins: Pin[]) => void
    const saves: Pin[][] = []
    const store = createPinStore({ load: () => new Promise<Pin[]>(r => { resolve = r }), save: pins => { saves.push(pins) } })
    store.add(env('NEW'))
    expect(saves).toEqual([])
    resolve([env('OLD')])
    await Promise.resolve()
    await Promise.resolve()
    expect(saves).toEqual([[env('OLD'), env('NEW')]])
  })

  it('keeps one save in flight and ends on the last state', async () => {
    const releases: Array<() => void> = []
    const saves: Pin[][] = []
    const store = createPinStore({
      load: () => [],
      save: pins => { saves.push(pins); return new Promise<void>(r => { releases.push(r) }) },
    })
    store.add(env('A'))
    store.add(env('B'))
    store.add(env('C'))
    expect(saves).toEqual([[env('A')]])
    releases[0]()
    await Promise.resolve()
    await Promise.resolve()
    expect(saves).toEqual([[env('A')], [env('A'), env('B'), env('C')]])
    releases[1]()
    await Promise.resolve()
    await Promise.resolve()
    expect(saves).toHaveLength(2)
  })

  it('follows what the adapter pushes, and stops after destroy', () => {
    const { adapter, push, hasListener } = memoryAdapter()
    const store = createPinStore(adapter)
    push([env('FROM_ELSEWHERE'), env('FROM_ELSEWHERE'), { kind: 'bogus' } as unknown as Pin])
    expect(store.getPins()).toEqual([env('FROM_ELSEWHERE')])
    store.destroy()
    expect(hasListener()).toBe(false)
  })
})

describe('sanitizePins', () => {
  it('drops what is not a pin', () => {
    expect(sanitizePins([null, 3, 'x', { kind: 'env' }, { kind: 'env', name: '' }, { kind: 'metric', id: 4 }, env('OK')])).toEqual([env('OK')])
    expect(sanitizePins('nope')).toEqual([])
  })
})

describe('local storage adapter', () => {
  it('writes { v: 1, pins } under a versioned key and reads it back', () => {
    const store = createPinStore(createLocalStorageAdapter())
    store.add(env('A'))
    expect(JSON.parse(localStorage.getItem(PINS_STORAGE_KEY)!)).toEqual({ v: 1, pins: [env('A')] })
    expect(createPinStore(createLocalStorageAdapter()).getPins()).toEqual([env('A')])
  })

  it('reads corrupted content as no pins', () => {
    localStorage.setItem(PINS_STORAGE_KEY, '{not json')
    expect(createPinStore(createLocalStorageAdapter()).getPins()).toEqual([])
  })

  it('ignores another version', () => {
    localStorage.setItem(PINS_STORAGE_KEY, JSON.stringify({ v: 2, pins: [env('A')] }))
    expect(createPinStore(createLocalStorageAdapter()).getPins()).toEqual([])
  })

  it('ignores a content of the wrong shape', () => {
    localStorage.setItem(PINS_STORAGE_KEY, JSON.stringify({ v: 1, pins: 'x' }))
    expect(createPinStore(createLocalStorageAdapter()).getPins()).toEqual([])
    localStorage.setItem(PINS_STORAGE_KEY, 'null')
    expect(createPinStore(createLocalStorageAdapter()).getPins()).toEqual([])
  })

  it('keeps the pins in memory when localStorage throws', () => {
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => { throw new Error('denied') })
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('denied') })
    const store = createPinStore(createLocalStorageAdapter())
    expect(() => store.add(env('MEM'))).not.toThrow()
    expect(createPinStore(createLocalStorageAdapter()).getPins()).toContainEqual(env('MEM'))
  })

  it('follows the storage event of another tab', () => {
    const store = createPinStore(createLocalStorageAdapter())
    const listener = vi.fn()
    store.subscribe(listener)
    localStorage.setItem(PINS_STORAGE_KEY, JSON.stringify({ v: 1, pins: [env('OTHER_TAB')] }))
    window.dispatchEvent(new StorageEvent('storage', { key: PINS_STORAGE_KEY }))
    expect(store.getPins()).toEqual([env('OTHER_TAB')])
    expect(listener).toHaveBeenCalled()
  })

  it('ignores the storage event of another key', () => {
    const store = createPinStore(createLocalStorageAdapter())
    window.dispatchEvent(new StorageEvent('storage', { key: 'profiler-theme' }))
    expect(store.getPins()).toEqual([])
  })

  it('stops listening to the storage event after destroy', () => {
    const store = createPinStore(createLocalStorageAdapter())
    store.destroy()
    localStorage.setItem(PINS_STORAGE_KEY, JSON.stringify({ v: 1, pins: [env('LATE')] }))
    window.dispatchEvent(new StorageEvent('storage', { key: PINS_STORAGE_KEY }))
    expect(store.getPins()).toEqual([])
  })
})

describe('injected adapter', () => {
  it('is used when window.__PROFILER_PIN_ADAPTER__ is valid', () => {
    const { adapter, saved } = memoryAdapter([metric('db.queries')])
    window.__PROFILER_PIN_ADAPTER__ = adapter
    const store = createPinStore(resolvePinAdapter())
    expect(store.getPins()).toEqual([metric('db.queries')])
    store.add(env('A'))
    expect(saved).toHaveLength(1)
    expect(localStorage.getItem(PINS_STORAGE_KEY)).toBeNull()
  })

  it('falls back to localStorage when the injected object is unusable', () => {
    window.__PROFILER_PIN_ADAPTER__ = { load: 'nope' } as unknown as PinAdapter
    createPinStore(resolvePinAdapter()).add(env('A'))
    expect(localStorage.getItem(PINS_STORAGE_KEY)).not.toBeNull()
  })
})
