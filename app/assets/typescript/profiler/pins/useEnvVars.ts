import { useCallback, useEffect, useRef, useState } from 'preact/hooks'
import { getEnvVars, resetEnvVar, updateEnvVar } from '../generated/api'
import type { EnvOverride } from '../dashboard/types'

// The value the profiler shows in place of a hidden one (Profiler::Redaction::MASK).
export const FILTERED_MASK = '[FILTERED]'

export type EnvStatus = 'idle' | 'loading' | 'ready' | 'error' | 'off'

export interface EnvState {
  status: EnvStatus
  editor: 'off' | 'read' | 'write' | undefined
  variables: Record<string, string>
  overrides: Record<string, EnvOverride>
  writable: string[]
}

export interface EnvVars extends EnvState {
  refresh: () => Promise<void>
  update: (key: string, value: string) => Promise<void>
  reset: (key: string) => Promise<void>
}

const OFF: EnvState = { status: 'off', editor: 'off', variables: {}, overrides: {}, writable: [] }
const IDLE: EnvState = { status: 'idle', editor: undefined, variables: {}, overrides: {}, writable: [] }

function messageOf(error: unknown): string {
  const e = error as { status?: number; data?: { error?: string }; message?: string }
  if (e?.data?.error) return e.data.error
  if (e?.status) return `HTTP ${e.status}`
  return 'Network error'
}

// The environment variables of the app, as the env_vars route answers them. Loaded on demand
// (refresh), after a write, and when the window regains focus while a pin needs the values: no
// polling. A 403 means env_editor is :off: the state becomes off for good and nothing is asked
// again. profileEditor is the mode the displayed profile recorded; off there skips the route.
export function useEnvVars(profileEditor: string | undefined, wanted: boolean): EnvVars {
  const [state, setState] = useState<EnvState>(profileEditor === 'off' ? OFF : IDLE)
  const off = useRef(profileEditor === 'off')
  const inflight = useRef<Promise<void> | null>(null)
  const alive = useRef(true)

  useEffect(() => {
    alive.current = true
    return () => { alive.current = false }
  }, [])

  useEffect(() => {
    if (profileEditor === 'off') {
      off.current = true
      setState(OFF)
    }
  }, [profileEditor])

  const markOff = useCallback(() => {
    off.current = true
    if (alive.current) setState(OFF)
  }, [])

  const refresh = useCallback((): Promise<void> => {
    if (off.current) return Promise.resolve()
    if (inflight.current) return inflight.current
    setState(s => (s.status === 'ready' ? s : { ...s, status: 'loading' }))
    const run = getEnvVars()
      .then(data => {
        if (!alive.current) return
        if (data.editor === 'off') return markOff()
        setState({
          status: 'ready',
          editor: data.editor,
          variables: data.variables ?? {},
          overrides: data.overrides ?? {},
          writable: data.writable ?? [],
        })
      })
      .catch(error => {
        if ((error as { status?: number })?.status === 403) return markOff()
        if (alive.current) setState(s => ({ ...s, status: 'error' }))
      })
      .finally(() => { inflight.current = null })
    inflight.current = run
    return run
  }, [markOff])

  // A refused write names the mode: off hides everything, anything else is the caller's message.
  const write = useCallback(async (call: () => Promise<unknown>): Promise<void> => {
    try {
      await call()
    } catch (error) {
      const e = error as { status?: number; data?: { editor?: string } }
      if (e?.status === 403 && e.data?.editor === 'off') markOff()
      throw new Error(messageOf(error))
    }
    await refresh()
  }, [markOff, refresh])

  const update = useCallback((key: string, value: string) => write(() => updateEnvVar({ key, value })), [write])
  const reset = useCallback((key: string) => write(() => resetEnvVar({ key })), [write])

  useEffect(() => {
    if (!wanted) return
    refresh()
    const onFocus = () => { refresh() }
    window.addEventListener('focus', onFocus)
    return () => window.removeEventListener('focus', onFocus)
  }, [wanted, refresh])

  return { ...state, refresh, update, reset }
}
