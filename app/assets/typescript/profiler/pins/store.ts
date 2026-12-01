import { useEffect, useState } from 'preact/hooks'
import { storageGet, storageSet } from '../storage'
import { MAX_PINS, Pin, pinKey, sanitizePins } from './model'

// Where the pins live. The default keeps them in the localStorage of the page. An extension
// can replace it by setting window.__PROFILER_PIN_ADAPTER__ before the toolbar mounts: the
// toolbar reads it once, at mount, and uses it for load, save and, when present, subscribe.
// load and save may return promises. subscribe(cb) calls cb with the full list when another
// context changed it, and may return a function that stops the notifications.
export interface PinAdapter {
  load(): Pin[] | Promise<Pin[]>
  save(pins: Pin[]): void | Promise<void>
  subscribe?(callback: (pins: Pin[]) => void): (() => void) | void
}

declare global {
  interface Window {
    __PROFILER_PIN_ADAPTER__?: PinAdapter
  }
}

export const PINS_STORAGE_KEY = 'profiler-pins:v1'
const STORAGE_VERSION = 1

function parseStored(raw: string | null): Pin[] {
  if (!raw) return []
  try {
    const parsed = JSON.parse(raw)
    if (!parsed || typeof parsed !== 'object' || parsed.v !== STORAGE_VERSION) return []
    return sanitizePins(parsed.pins)
  } catch {
    return []
  }
}

// JSON { v: 1, pins } under one key, shared between tabs by the storage event. Goes through
// storage.ts, so a localStorage that throws leaves the pins in memory for the life of the page.
export function createLocalStorageAdapter(): PinAdapter {
  return {
    load: () => parseStored(storageGet(PINS_STORAGE_KEY)),
    save: pins => storageSet(PINS_STORAGE_KEY, JSON.stringify({ v: STORAGE_VERSION, pins })),
    subscribe: callback => {
      const onStorage = (e: StorageEvent) => {
        if (e.key === PINS_STORAGE_KEY || e.key === null) callback(parseStored(storageGet(PINS_STORAGE_KEY)))
      }
      window.addEventListener('storage', onStorage)
      return () => window.removeEventListener('storage', onStorage)
    },
  }
}

function usableAdapter(candidate: unknown): candidate is PinAdapter {
  return !!candidate && typeof (candidate as PinAdapter).load === 'function' && typeof (candidate as PinAdapter).save === 'function'
}

export function resolvePinAdapter(): PinAdapter {
  let injected: unknown
  try { injected = window.__PROFILER_PIN_ADAPTER__ } catch { injected = undefined }
  return usableAdapter(injected) ? injected : createLocalStorageAdapter()
}

export interface PinStore {
  getPins(): Pin[]
  has(pin: Pin): boolean
  add(pin: Pin): boolean
  remove(pin: Pin): void
  toggle(pin: Pin): void
  subscribe(listener: () => void): () => void
  destroy(): void
}

// Pins in order of addition, no duplicate, at most MAX_PINS. Nothing here throws: an adapter
// that fails leaves the pins of the page as they are.
export function createPinStore(adapter: PinAdapter): PinStore {
  let pins: Pin[] = []
  let touched = false
  let destroyed = false
  // An asynchronous load has not answered yet: nothing is saved until it has, or the stored
  // list would be overwritten by the few pins touched meanwhile.
  let loading = false
  const removedWhileLoading = new Set<string>()
  // One save at a time; changes made while one is in flight are saved afterwards, last state wins.
  let saving = false
  let dirty = false
  const listeners = new Set<() => void>()
  let unsubscribe: (() => void) | void

  const emit = () => listeners.forEach(listener => listener())

  const persist = () => {
    if (loading || saving) {
      dirty = true
      return
    }
    dirty = false
    const done = () => {
      saving = false
      if (dirty && !destroyed) persist()
    }
    saving = true
    try {
      const result = adapter.save(pins)
      if (result && typeof (result as Promise<void>).then === 'function') {
        (result as Promise<void>).then(done, done)
        return
      }
    } catch {
      // The pins stay in memory.
    }
    done()
  }

  const replace = (next: Pin[]) => {
    pins = sanitizePins(next)
    emit()
  }

  const loaded = (result: unknown) => {
    loading = false
    if (destroyed) return
    // A pin added before an asynchronous load answered is kept after the stored ones, and one
    // removed meanwhile does not come back with them.
    const fromAdapter = sanitizePins(result).filter(pin => !removedWhileLoading.has(pinKey(pin)))
    replace(touched ? [...fromAdapter, ...pins] : fromAdapter)
    removedWhileLoading.clear()
    if (touched) persist()
  }

  const loadFailed = () => {
    loading = false
    removedWhileLoading.clear()
    if (!destroyed && touched) persist()
  }

  try {
    const result = adapter.load()
    if (result && typeof (result as Promise<Pin[]>).then === 'function') {
      loading = true
      ;(result as Promise<Pin[]>).then(loaded, loadFailed)
    } else {
      pins = sanitizePins(result)
    }
  } catch {
    pins = []
  }

  try {
    unsubscribe = adapter.subscribe?.(next => { if (!destroyed) replace(next) })
  } catch {
    unsubscribe = undefined
  }

  const has = (pin: Pin) => pins.some(p => pinKey(p) === pinKey(pin))

  const store: PinStore = {
    getPins: () => pins,
    has,
    add(pin) {
      const [clean] = sanitizePins([pin])
      if (!clean || has(clean) || pins.length >= MAX_PINS) return false
      touched = true
      pins = [...pins, clean]
      persist()
      emit()
      return true
    },
    remove(pin) {
      if (!has(pin)) return
      touched = true
      if (loading) removedWhileLoading.add(pinKey(pin))
      pins = pins.filter(p => pinKey(p) !== pinKey(pin))
      persist()
      emit()
    },
    toggle(pin) {
      if (has(pin)) store.remove(pin)
      else store.add(pin)
    },
    subscribe(listener) {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    },
    destroy() {
      destroyed = true
      listeners.clear()
      if (typeof unsubscribe === 'function') unsubscribe()
    },
  }
  return store
}

export function usePins(store: PinStore): Pin[] {
  const [pins, setPins] = useState(store.getPins())
  useEffect(() => {
    setPins(store.getPins())
    return store.subscribe(() => setPins(store.getPins()))
  }, [store])
  return pins
}
