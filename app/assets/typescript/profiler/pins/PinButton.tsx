import { Pin, MAX_PINS } from './model'
import { PinsBoundary, usePinsContext } from './PinsContext'

function PinIcon({ filled }: { filled: boolean }) {
  return (
    <svg viewBox="0 0 16 16" width="12" height="12" aria-hidden="true" focusable="false">
      <path
        d="M9.5 1.5l5 5-1.6.6-2.4 2.4.3 3-1 1-3-3-4 4-.7-.7 4-4-3-3 1-1 3 .3 2.4-2.4z"
        fill={filled ? 'currentColor' : 'none'}
        stroke="currentColor"
        stroke-width="1.2"
        stroke-linejoin="round"
      />
    </svg>
  )
}

interface Props {
  pin: Pin
  label: string
}

function PinButtonInner({ pin, label }: Props) {
  const { enabled, store, pins } = usePinsContext()
  if (!enabled || !store) return null

  const pinned = pins.some(p => (p.kind === 'env' ? pin.kind === 'env' && pin.name === p.name : pin.kind === 'metric' && pin.id === p.id))
  const full = !pinned && pins.length >= MAX_PINS

  // The button sits inside the anchor of a toolbar item: the click must not follow the link.
  const swallow = (e: Event) => {
    e.preventDefault()
    e.stopPropagation()
  }
  // A disabled button inside a link can still let the click through, so the full state is
  // aria-disabled, out of the tab order, and the click is swallowed.
  const onClick = (e: Event) => {
    swallow(e)
    if (!full) store.toggle(pin)
  }

  return (
    <button
      type="button"
      class={`profiler-pin-button${pinned ? ' is-pinned' : ''}`}
      aria-pressed={pinned}
      aria-label={`${pinned ? 'Unpin' : 'Pin'} ${label}`}
      title={full ? `At most ${MAX_PINS} pins` : `${pinned ? 'Unpin' : 'Pin'} ${label}`}
      aria-disabled={full ? 'true' : undefined}
      tabIndex={full ? -1 : undefined}
      onClick={onClick}
      onAuxClick={swallow}
    >
      <PinIcon filled={pinned} />
    </button>
  )
}

export function PinButton(props: Props) {
  return <PinsBoundary><PinButtonInner {...props} /></PinsBoundary>
}
