import { useState } from 'preact/hooks'
import { EnvData } from '../../../dashboard/types'
import { PinButton } from '../../../pins/PinButton'
import { PinsBoundary, usePinsContext } from '../../../pins/PinsContext'

interface Props {
  envData: EnvData
}

// Rows shown at once; the filter narrows the rest.
export const ENV_PANEL_ROWS = 50

// Whatever happens in the filter field or on a pin icon stays there: this panel is inside the
// anchor of the toolbar item, and a click or a key must not follow the link or reach the page.
const keep = (e: Event) => e.stopPropagation()
// Spread in lowercase: jsdom has no onPointerDown property, so Preact would bind the wrong name
// there (the types only know the camel case).
const pointerDown = { onpointerdown: keep } as Record<string, unknown>
const swallow = (e: Event) => { e.preventDefault(); e.stopPropagation() }

function VariableList() {
  const { enabled, env } = usePinsContext()
  const [filter, setFilter] = useState('')
  if (!enabled || !env) return null

  const names = Object.keys(env.variables).sort()
  const needle = filter.trim().toLowerCase()
  const matching = needle ? names.filter(name => name.toLowerCase().includes(needle)) : names
  const shown = matching.slice(0, ENV_PANEL_ROWS)

  return (
    <>
      <input
        type="search"
        class="profiler-pin-filter"
        placeholder="Filter by name"
        aria-label="Filter variables by name"
        value={filter}
        onInput={e => setFilter((e.target as HTMLInputElement).value)}
        onClick={swallow}
        onAuxClick={swallow}
        onMouseDown={keep}
        {...pointerDown}
        onDragStart={swallow}
        onKeyDown={keep}
        onKeyUp={keep}
      />
      {env.status === 'loading' && names.length === 0 && <div class="profiler-pin-note">Loading...</div>}
      {env.status === 'error' && <div class="profiler-pin-note">Variables could not be loaded.</div>}
      {shown.map(name => (
        <div key={name} class="profiler-toolbar-panel-row profiler-pin-row">
          <span class="profiler-pin-name" title={name}>{name}</span>
          <strong class="profiler-pin-envvalue" title={env.variables[name]}>{env.variables[name]}</strong>
          <PinButton pin={{ kind: 'env', name }} label={name} />
        </div>
      ))}
      {matching.length > shown.length && (
        <div class="profiler-pin-note">{matching.length - shown.length} more, refine the filter</div>
      )}
      {needle && matching.length === 0 && names.length > 0 && <div class="profiler-pin-note">No variable matches</div>}
    </>
  )
}

export function EnvPanel({ envData }: Props) {
  return (
    <>
      <div class="profiler-toolbar-panel-header">
        Environment
      </div>
      <div class="profiler-toolbar-panel-content">
        <div class="profiler-toolbar-panel-row">
          <span>Variables</span>
          <strong>{envData.editor === 'off' ? 'disabled' : envData.total}</strong>
        </div>
        {envData.editor !== 'off' && <PinsBoundary><VariableList /></PinsBoundary>}
        <div class="profiler-pin-note">Click the panel to open the Env tab</div>
      </div>
    </>
  )
}
