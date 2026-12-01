import { describe, it, expect, vi, afterEach } from 'vitest'
import { render } from 'preact'
import { act } from 'preact/test-utils'
import { EnvTab } from '../../app/assets/typescript/profiler/components/dashboard/tabs/EnvTab'

const api = vi.hoisted(() => ({ getEnvVars: vi.fn() }))

vi.mock('../../app/assets/typescript/profiler/generated/api', () => ({
  getEnvVars: api.getEnvVars,
  useUpdateEnvVar: () => ({ mutateAsync: vi.fn() }),
  useResetEnvVar: () => ({ mutateAsync: vi.fn() }),
  useResetAllEnvVars: () => ({ mutateAsync: vi.fn() })
}))

let host: HTMLElement
afterEach(() => {
  render(null, host)
  host.remove()
  api.getEnvVars.mockReset()
})

async function mount(envData: any, readOnly = false) {
  host = document.createElement('div')
  document.body.appendChild(host)
  await act(() => render(<EnvTab envData={envData} readOnly={readOnly} />, host))
}

describe('EnvTab with config.env_editor = :off', () => {
  it('shows the disabled state for a profile that carries editor off, without asking the server', async () => {
    await mount({ variables: {}, total: 0, editor: 'off' }, true)
    expect(host.textContent).toContain('Environment variables are disabled')
    expect(api.getEnvVars).not.toHaveBeenCalled()
  })

  it('shows the disabled state when the server answers 403 with editor off', async () => {
    api.getEnvVars.mockRejectedValue(Object.assign(new Error('the environment editor is off'), { status: 403, data: { editor: 'off' } }))
    await mount({ variables: { FOO: 'bar' }, total: 1 })
    expect(host.textContent).toContain('Environment variables are disabled')
    expect(host.textContent).not.toContain('the environment editor is off (')
  })

  it('keeps the table when the server answers', async () => {
    api.getEnvVars.mockResolvedValue({ variables: { FOO: 'bar' }, total: 1, overrides: {} })
    await mount({ variables: { FOO: 'bar' }, total: 1 })
    expect(host.textContent).not.toContain('Environment variables are disabled')
    expect(host.textContent).toContain('Environment Variables')
  })
})
