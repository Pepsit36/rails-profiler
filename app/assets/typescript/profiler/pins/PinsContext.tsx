import { Component, ComponentChildren, createContext } from 'preact'
import { useContext, useEffect, useMemo, useState } from 'preact/hooks'
import type { Profile } from '../dashboard/types'
import { Pin } from './model'
import { PinStore, createPinStore, resolvePinAdapter, usePins } from './store'
import { EnvVars, useEnvVars } from './useEnvVars'

export interface PinsContextValue {
  // False when env_editor is :off: no pin, no pin icon, no env value anywhere.
  enabled: boolean
  profile: Profile | null
  pins: Pin[]
  store: PinStore | null
  env: EnvVars | null
}

export const DISABLED_PINS: PinsContextValue = { enabled: false, profile: null, pins: [], store: null, env: null }

export const PinsContext = createContext<PinsContextValue>(DISABLED_PINS)

export function usePinsContext(): PinsContextValue {
  return useContext(PinsContext)
}

interface BoundaryState { failed: boolean }

// A defect in the pins must not take the toolbar down: the children are shown again without
// pins. A failure of a plain pin component renders nothing (see PinsBoundary).
class ProviderBoundary extends Component<{ children: ComponentChildren }, BoundaryState> {
  state: BoundaryState = { failed: false }
  static getDerivedStateFromError(): BoundaryState { return { failed: true } }
  componentDidCatch(error: unknown): void { console.error('[Profiler] The pins failed:', error) }
  render() {
    if (!this.state.failed) return this.props.children
    return <PinsContext.Provider value={DISABLED_PINS}>{this.props.children}</PinsContext.Provider>
  }
}

export class PinsBoundary extends Component<{ children: ComponentChildren }, BoundaryState> {
  state: BoundaryState = { failed: false }
  static getDerivedStateFromError(): BoundaryState { return { failed: true } }
  componentDidCatch(error: unknown): void { console.error('[Profiler] A pin failed to render:', error) }
  render() {
    return this.state.failed ? null : this.props.children
  }
}

function Inner({ profile, children }: { profile: Profile; children: ComponentChildren }) {
  const [store] = useState(() => createPinStore(resolvePinAdapter()))
  useEffect(() => () => store.destroy(), [store])
  const pins = usePins(store)

  const profileEditor = (profile.collectors_data?.['env'] as { editor?: string } | undefined)?.editor
  const wanted = pins.some(pin => pin.kind === 'env')
  const env = useEnvVars(profileEditor, wanted, profile.token)

  const enabled = env.status !== 'off'
  const value = useMemo<PinsContextValue>(
    () => ({ enabled, profile, pins, store, env }),
    [enabled, profile, pins, store, env]
  )
  return <PinsContext.Provider value={value}>{children}</PinsContext.Provider>
}

export function PinsProvider({ profile, children }: { profile: Profile; children: ComponentChildren }) {
  return (
    <ProviderBoundary>
      <Inner profile={profile}>{children}</Inner>
    </ProviderBoundary>
  )
}
