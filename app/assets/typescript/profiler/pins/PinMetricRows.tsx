import { findMetric, readMetric } from './metrics'
import { PinButton } from './PinButton'
import { PinsBoundary, usePinsContext } from './PinsContext'

function Rows({ ids }: { ids: string[] }) {
  const { enabled, profile } = usePinsContext()
  if (!enabled || !profile) return null

  return (
    <>
      {ids.map(id => {
        const metric = findMetric(id)
        if (!metric) return null
        const reading = readMetric(metric, profile)
        return (
          <div key={id} class="profiler-toolbar-panel-row profiler-pin-row">
            <span>{metric.label}</span>
            <strong class={reading.className}>{reading.text}</strong>
            <PinButton pin={{ kind: 'metric', id }} label={metric.label} />
          </div>
        )
      })}
    </>
  )
}

// Rows of a hover panel for the numbers a pin can follow: label, current value, pin icon.
export function PinMetricRows({ ids }: { ids: string[] }) {
  return <PinsBoundary><Rows ids={ids} /></PinsBoundary>
}
