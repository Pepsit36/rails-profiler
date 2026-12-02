import { useEffect, useRef, useState } from 'preact/hooks'
import { findMetric, readMetric } from './metrics'
import { FILTERED_MASK, Pin, containsMask } from './model'
import { PinsBoundary, usePinsContext } from './PinsContext'
import { EnvVars } from './useEnvVars'

function RemoveButton({ label, onRemove }: { label: string; onRemove: () => void }) {
  return (
    <button type="button" class="profiler-pin-remove" aria-label={`Unpin ${label}`} title={`Unpin ${label}`} onClick={onRemove}>
      <span aria-hidden="true">×</span>
    </button>
  )
}

function MetricChip({ id, onRemove }: { id: string; onRemove: () => void }) {
  const { profile } = usePinsContext()
  const metric = findMetric(id)
  const reading = readMetric(metric, profile!)
  const label = metric?.label ?? id
  return (
    <span class={`profiler-pin${reading.absent ? ' is-absent' : ''}`} title={reading.absent ? `${label}: not in this profile` : label}>
      <span class="profiler-pin-label">{label}</span>
      <span class={`profiler-pin-value ${reading.className}`}>{reading.text}</span>
      <RemoveButton label={label} onRemove={onRemove} />
    </span>
  )
}

function isBoolean(value: string): boolean {
  return value === 'true' || value === 'false'
}

function EnvChip({ name, env, onRemove }: { name: string; env: EnvVars; onRemove: () => void }) {
  const [editing, setEditing] = useState(false)
  const [draft, setDraft] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const input = useRef<HTMLInputElement>(null)
  const valueButton = useRef<HTMLButtonElement>(null)
  // Where the focus goes once the chip has re-rendered (a disabled or removed control drops it).
  const wantFocus = useRef<'input' | 'value' | null>(null)

  useEffect(() => {
    if (editing) input.current?.focus()
  }, [editing])

  useEffect(() => {
    if (busy || !wantFocus.current) return
    const target = wantFocus.current === 'input' ? input.current : valueButton.current
    wantFocus.current = null
    target?.focus()
  })

  const loaded = env.status === 'ready' || Object.keys(env.variables).length > 0
  const defined = Object.prototype.hasOwnProperty.call(env.variables, name)
  const value = defined ? env.variables[name] : undefined
  const masked = value !== undefined && containsMask(value)
  const overridden = Object.prototype.hasOwnProperty.call(env.overrides, name)
  const writeMode = env.editor === 'write'
  // The text for screen readers that replaces the visual badge of an overridden variable.
  const overriddenId = `pf-overridden-${name}`
  const writable = writeMode && env.writable.includes(name)
  const editable = loaded && defined && !masked && writable && !env.stale
  const resettable = overridden && writable && !env.stale

  const apply = async (next: string) => {
    setBusy(true)
    setError(null)
    try {
      await env.update(name, next)
      setEditing(false)
      wantFocus.current = 'value'
    } catch (e) {
      setError((e as Error).message)
      wantFocus.current = editing ? 'input' : 'value'
    } finally {
      setBusy(false)
    }
  }

  const submit = () => {
    if (busy) return
    // An empty value would delete the variable on the server. The chip does not offer that:
    // the Env tab of the dashboard does, with its own confirmation.
    if (containsMask(draft)) {
      setError('A value containing [FILTERED] cannot be sent')
      return
    }
    if (draft === '') {
      setError('Empty value refused here (it would delete the variable)')
      return
    }
    if (draft === value) {
      setEditing(false)
      return
    }
    apply(draft)
  }

  const onKeyDown = (e: KeyboardEvent) => {
    e.stopPropagation()
    if (e.key === 'Enter') {
      e.preventDefault()
      submit()
    } else if (e.key === 'Escape') {
      e.preventDefault()
      setEditing(false)
      setError(null)
      wantFocus.current = 'value'
    }
  }

  // The field sits next to a link in some hosts: a middle click, a press or a drag that starts
  // in it must stay in it.
  const keep = (e: Event) => e.stopPropagation()
  const swallow = (e: Event) => { e.preventDefault(); e.stopPropagation() }
  // Lowercase on purpose, see the filter of the Env panel.
  const pointerDown = { onpointerdown: keep } as Record<string, unknown>

  const reset = async () => {
    setBusy(true)
    setError(null)
    try {
      await env.reset(name)
    } catch (e) {
      setError((e as Error).message)
      wantFocus.current = 'value'
    } finally {
      setBusy(false)
    }
  }

  let title = name
  if (!loaded) title = env.status === 'error' ? `${name}: could not be loaded` : `${name}: loading`
  else if (!defined) title = `${name}: not set`
  else if (masked) title = `${name}: ${value === FILTERED_MASK ? 'hidden' : 'partly hidden'}, cannot be edited`
  else if (env.stale) title = `${name}: may be out of date, refresh failed`
  else if (writeMode && !writable) title = `${name}: read only, not in env_write_allowlist`
  else if (!writeMode) title = `${name}: read only`

  let body
  if (!loaded) {
    body = <span class="profiler-pin-value">{env.status === 'error' ? '?' : '…'}</span>
  } else if (!defined) {
    body = <span class="profiler-pin-value">not set</span>
  } else if (editing) {
    body = (
      <input
        ref={input}
        class="profiler-pin-input"
        type="text"
        value={draft}
        readOnly={busy}
        aria-label={`New value of ${name}`}
        onInput={e => setDraft((e.target as HTMLInputElement).value)}
        onKeyDown={onKeyDown}
        onAuxClick={swallow}
        onMouseDown={keep}
        {...pointerDown}
        onDragStart={swallow}
        onBlur={() => { if (!busy) { setEditing(false); setError(null) } }}
      />
    )
  } else if (editable && isBoolean(value!)) {
    body = (
      <button
        ref={valueButton}
        type="button"
        role="switch"
        aria-checked={value === 'true'}
        aria-disabled={busy ? 'true' : undefined}
        aria-label={`${name}`}
        aria-describedby={overridden ? overriddenId : undefined}
        class={`profiler-pin-switch${value === 'true' ? ' is-on' : ''}`}
        onClick={() => { if (!busy) apply(value === 'true' ? 'false' : 'true') }}
        onBlur={() => { if (!busy) setError(null) }}
      >
        <span class="profiler-pin-switch-knob" aria-hidden="true" />
        <span class="profiler-pin-value">{value}</span>
      </button>
    )
  } else if (editable) {
    body = (
      <button
        ref={valueButton}
        type="button"
        class="profiler-pin-value profiler-pin-edit"
        title="Edit the value"
        aria-label={`Edit ${name}`}
        aria-describedby={overridden ? overriddenId : undefined}
        onClick={() => { setDraft(value!); setError(null); setEditing(true) }}
        onBlur={() => { if (!busy) setError(null) }}
      >
        {value === '' ? '(empty)' : value}
      </button>
    )
  } else {
    body = <span class="profiler-pin-value">{value === '' ? '(empty)' : value}</span>
  }

  const absent = loaded && !defined
  // A value that is there but cannot be changed from the bar (not hidden, not out of date).
  const readOnly = loaded && defined && !masked && !env.stale && !writable
  return (
    <span class={`profiler-pin profiler-pin--env${absent ? ' is-absent' : ''}${overridden ? ' is-overridden' : ''}${error ? ' has-error' : ''}${env.stale ? ' is-stale' : ''}`} title={title}>
      {overridden && <span class="profiler-pin-dot" aria-hidden="true" />}
      <span class="profiler-pin-label">{name}</span>
      {overridden && <span class="profiler-pin-sr" id={overriddenId}>overridden</span>}
      {body}
      {readOnly && <span class="profiler-pin-tag">read only</span>}
      {env.stale && loaded && (
        <button type="button" class="profiler-pin-refresh" aria-label={`Refresh ${name}`} title="Out of date, read it again" onClick={() => { env.refresh() }}>
          <span aria-hidden="true">⟳</span>
        </button>
      )}
      {resettable && !editing && (
        <button type="button" class="profiler-pin-reset" aria-label={`Reset ${name} to its original value`} title="Reset to the original value" disabled={busy} onClick={reset}>
          <span aria-hidden="true">↺</span>
        </button>
      )}
      <RemoveButton label={name} onRemove={onRemove} />
      {error && <span class="profiler-pin-error" role="alert" title={error}>{error}</span>}
    </span>
  )
}

function Chips() {
  const { enabled, profile, pins, store, env } = usePinsContext()
  if (!enabled || !store || !profile || !env || pins.length === 0) return null

  return (
    <div class="profiler-pinbar" role="group" aria-label="Pinned values">
      <span class="profiler-pinbar-title" aria-hidden="true">Pins</span>
      {pins.map((pin: Pin) => pin.kind === 'env'
        ? <PinsBoundary key={`env:${pin.name}`}><EnvChip name={pin.name} env={env} onRemove={() => store.remove(pin)} /></PinsBoundary>
        : <PinsBoundary key={`metric:${pin.id}`}><MetricChip id={pin.id} onRemove={() => store.remove(pin)} /></PinsBoundary>
      )}
      <a
        class="profiler-pinbar-add"
        href={`/_profiler/profiles/${profile.token}?tab=env`}
        title="Hover an item of the bar and click its pin icon to pin a value"
      >
        + pin
      </a>
    </div>
  )
}

// The pins of the bar: one flat cell per pin, in the order they were added. It sits next to the
// toolbar items, never inside one, so its fields are not under an anchor or a hover panel.
export function PinBar() {
  return <PinsBoundary><Chips /></PinsBoundary>
}
