import { useCallback, useEffect, useRef, useState } from 'preact/hooks'
import { getEnvVars, resetEnvVar, updateEnvVar } from '../generated/api'
import type { EnvOverride } from '../dashboard/types'
import { containsMask } from './model'

export type EnvStatus = 'idle' | 'loading' | 'ready' | 'error' | 'off'

export interface EnvState {
  status: EnvStatus
  editor: 'off' | 'read' | 'write' | undefined
  variables: Record<string, string>
  overrides: Record<string, EnvOverride>
  writable: string[]
  // The values on screen may be older than the server: a read failed after a successful write,
  // or the last read failed. Nothing is edited or reset while this is true.
  stale: boolean
}

export interface EnvVars extends EnvState {
  refresh: () => Promise<void>
  // Like refresh, but does nothing when the last answer is less than ENV_GRACE_MS old.
  ensure: () => Promise<void>
  update: (key: string, value: string) => Promise<void>
  reset: (key: string) => Promise<void>
}

// An opening of the Env panel reads the variables at most once in this delay.
export const ENV_GRACE_MS = 10_000

const OFF: EnvState = { status: 'off', editor: 'off', variables: {}, overrides: {}, writable: [], stale: false }
const IDLE: EnvState = { status: 'idle', editor: undefined, variables: {}, overrides: {}, writable: [], stale: false }

function messageOf(error: unknown): string {
  const e = error as { status?: number; data?: { error?: string }; message?: string }
  if (e?.data?.error) return e.data.error
  if (e?.status) return `HTTP ${e.status}`
  return 'Network error'
}

// Only a 403 whose body names editor off means env_editor is :off; any other refusal
// (authorization, Origin) is an ordinary error.
function refusesAsOff(error: unknown): boolean {
  const e = error as { status?: number; data?: { editor?: string } }
  return e?.status === 403 && e.data?.editor === 'off'
}

// The environment variables of the app, as the env_vars route answers them. Loaded on demand
// (refresh, ensure), after a write, and when the window regains focus while a pin needs the
// values: no polling. profileEditor is the mode the displayed profile recorded; off there skips
// the route. An off learnt from the route holds until the displayed profile (profileId or its
// editor) changes, then it is asked again.
export function useEnvVars(profileEditor: string | undefined, wanted: boolean, profileId?: string): EnvVars {
  const [state, setState] = useState<EnvState>(profileEditor === 'off' ? OFF : IDLE)
  const off = useRef(profileEditor === 'off')
  const inflight = useRef<Promise<void> | null>(null)
  const inflightEpoch = useRef(0)
  const queued = useRef<Promise<void> | null>(null)
  // Bumped by each successful write: an answer to a read started before it is dropped.
  const epoch = useRef(0)
  const lastAnswer = useRef(0)
  const alive = useRef(true)

  useEffect(() => {
    alive.current = true
    return () => { alive.current = false }
  }, [])

  useEffect(() => {
    const isOff = profileEditor === 'off'
    off.current = isOff
    setState(s => (isOff ? OFF : s.status === 'off' ? IDLE : s))
  }, [profileEditor, profileId])

  const markOff = useCallback(() => {
    off.current = true
    if (alive.current) setState(OFF)
  }, [])

  const start = useCallback((): Promise<void> => {
    const mine = epoch.current
    inflightEpoch.current = mine
    setState(s => (s.status === 'ready' || s.status === 'loading' ? s : { ...s, status: 'loading' }))
    const run = getEnvVars()
      .then(data => {
        lastAnswer.current = Date.now()
        if (!alive.current || mine !== epoch.current) return
        if (data.editor === 'off') return markOff()
        setState({
          status: 'ready',
          editor: data.editor,
          variables: data.variables ?? {},
          overrides: data.overrides ?? {},
          writable: data.writable ?? [],
          stale: false,
        })
      })
      .catch(error => {
        lastAnswer.current = Date.now()
        if (!alive.current || mine !== epoch.current) return
        if (refusesAsOff(error)) return markOff()
        setState(s => (s.status === 'ready' ? { ...s, stale: true } : { ...s, status: 'error' }))
      })
      .finally(() => { if (inflight.current === run) inflight.current = null })
    inflight.current = run
    return run
  }, [markOff])

  const refresh = useCallback((): Promise<void> => {
    if (off.current) return Promise.resolve()
    if (inflight.current) {
      if (inflightEpoch.current === epoch.current) return inflight.current
      // The read in flight started before a write: its answer is dropped, so one more read
      // follows it (a single one, however many callers wait) and settles after the write.
      if (!queued.current) {
        queued.current = inflight.current.then(() => {
          queued.current = null
          return inflight.current ?? start()
        })
      }
      return queued.current
    }
    return start()
  }, [start])

  const ensure = useCallback((): Promise<void> => {
    if (off.current) return Promise.resolve()
    const fresh = Date.now() - lastAnswer.current < ENV_GRACE_MS
    if (fresh && !inflight.current) return Promise.resolve()
    return refresh()
  }, [refresh])

  // A refused write names the mode: off hides everything, anything else is the caller's message.
  // Once a write went through, what is on screen is older than the server until a read after it
  // answers: stale, and the read is not allowed to be one that started before the write.
  const write = useCallback(async (call: () => Promise<unknown>): Promise<void> => {
    try {
      await call()
    } catch (error) {
      if (refusesAsOff(error)) markOff()
      throw new Error(messageOf(error))
    }
    epoch.current += 1
    if (alive.current) setState(s => (s.status === 'ready' ? { ...s, stale: true } : s))
    await refresh()
  }, [markOff, refresh])

  const update = useCallback((key: string, value: string) => {
    // A value that contains the mask is a hidden one coming back: never sent.
    if (containsMask(value)) return Promise.reject(new Error('A value containing [FILTERED] cannot be sent'))
    return write(() => updateEnvVar({ key, value }))
  }, [write])
  const reset = useCallback((key: string) => write(() => resetEnvVar({ key })), [write])

  useEffect(() => {
    if (!wanted) return
    refresh()
    const onFocus = () => { refresh() }
    window.addEventListener('focus', onFocus)
    return () => window.removeEventListener('focus', onFocus)
  }, [wanted, refresh, profileId, profileEditor])

  return { ...state, refresh, ensure, update, reset }
}
