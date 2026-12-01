import { vi } from 'vitest'
import type { Profile } from '../dashboard/types'
import type { Pin } from './model'
import type { PinAdapter } from './store'

export function makeProfile(editor?: 'off' | 'read' | 'write', token = 't'): Profile {
  return {
    token, status: 200, duration: 12.5, method: 'GET', path: '/',
    collectors_data: {
      request: {},
      database: { total_queries: 3, total_duration: 4.2, slow_queries: 1, cached_queries: 0, queries: [] },
      ...(editor ? { env: { editor, total: 3, variables: {} } } : {}),
    },
  } as unknown as Profile
}

// Pins preloaded through the injected adapter, as an extension would provide them.
export function injectPins(pins: Pin[]): PinAdapter {
  const adapter: PinAdapter = { load: () => pins, save: vi.fn() }
  window.__PROFILER_PIN_ADAPTER__ = adapter
  return adapter
}

export function envAnswer(over: Record<string, unknown> = {}) {
  return {
    editor: 'write',
    variables: { PLAIN: 'abc', FLAG: 'true', OFF_FLAG: 'false', SECRET: '[FILTERED]', LOCKED: 'x' },
    overrides: {},
    writable: ['PLAIN', 'FLAG', 'OFF_FLAG', 'SECRET'],
    total: 5,
    ...over,
  }
}
