// A pin is a value the toolbar keeps in view: an environment variable (read, and edited in
// place when the server allows it) or one of the numbers the toolbar already shows.
export type Pin =
  | { kind: 'env'; name: string }
  | { kind: 'metric'; id: string }

export const MAX_PINS = 24
const MAX_NAME_LENGTH = 256

export function pinKey(pin: Pin): string {
  return pin.kind === 'env' ? `env:${pin.name}` : `metric:${pin.id}`
}

function validString(value: unknown): value is string {
  return typeof value === 'string' && value.length > 0 && value.length <= MAX_NAME_LENGTH
}

// Keeps the well formed pins of an untrusted list (storage, an injected adapter), drops
// duplicates and anything past the cap, in order.
export function sanitizePins(raw: unknown): Pin[] {
  if (!Array.isArray(raw)) return []
  const seen = new Set<string>()
  const pins: Pin[] = []
  for (const item of raw) {
    if (pins.length >= MAX_PINS) break
    if (!item || typeof item !== 'object') continue
    const candidate = item as Record<string, unknown>
    let pin: Pin | null = null
    if (candidate.kind === 'env' && validString(candidate.name)) pin = { kind: 'env', name: candidate.name }
    else if (candidate.kind === 'metric' && validString(candidate.id)) pin = { kind: 'metric', id: candidate.id }
    if (!pin) continue
    const key = pinKey(pin)
    if (seen.has(key)) continue
    seen.add(key)
    pins.push(pin)
  }
  return pins
}

// The value the profiler shows in place of a hidden one (Profiler::Redaction::MASK). A value
// that merely contains it (a URL with a hidden password, say) is hidden in part: it is shown as
// it comes, never edited from a chip and never sent back.
export const FILTERED_MASK = '[FILTERED]'

export function containsMask(value: string): boolean {
  return value.includes(FILTERED_MASK)
}
