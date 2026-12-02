import { render } from 'preact'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { ToolbarMount } from './components/toolbar/ToolbarMount'
import { ToolbarErrorBoundary } from './components/toolbar/ToolbarErrorBoundary'
import { isToggleShortcut } from './shortcut'
import { storageGet, storageSet } from './storage'
import { TOOLBAR_STATE_EVENT, ToolbarState, followBarHeight, syncHandle } from './toolbar-handle'

declare global {
  interface Window {
    __PROFILER_PARENT_TOKEN__?: string
    __PROFILER_INTERCEPTOR_ACTIVE__?: boolean
    __PROFILER_REFRESH_TOOLBAR__?: () => void
    __PROFILER_TOOLBAR_TEARDOWN__?: () => void
  }
}

const ANIM_MS = 280

function applyTheme(elements: HTMLElement[]): void {
  const stored = storageGet('profiler-theme')
  const theme = stored === 'light' ? 'light'
    : stored === 'dark' ? 'dark'
    : (window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark')
  elements.forEach(el => el.setAttribute('data-theme', theme))
}

const toolbarQueryClient = new QueryClient({
  defaultOptions: { queries: { staleTime: 30_000, retry: 1 } },
})

function mountToolbar(): void {
  const el = document.getElementById('profiler-toolbar') as HTMLElement
  const toggleEl = document.getElementById('profiler-toolbar-toggle') as HTMLElement
  if (!el || !toggleEl) return

  const token = el.dataset.token
  if (!token) return

  // A Turbo Drive visit replaces the body and runs this script again for the new page: the
  // toolbar of the previous page is unmounted, which stops its update checks, and its window
  // and document listeners are removed.
  window.__PROFILER_TOOLBAR_TEARDOWN__?.()
  const listeners = new AbortController()
  const { signal } = listeners
  const teardown = (): void => {
    listeners.abort()
    render(null, el)
    if (window.__PROFILER_TOOLBAR_TEARDOWN__ === teardown) delete window.__PROFILER_TOOLBAR_TEARDOWN__
  }
  window.__PROFILER_TOOLBAR_TEARDOWN__ = teardown
  // A visit to a page the profiler left alone brings no new toolbar to do it.
  document.addEventListener('turbo:load', () => {
    if (!el.isConnected) teardown()
  }, { signal })

  const themeEls = [el, toggleEl]
  applyTheme(themeEls)

  window.addEventListener('storage', (e) => {
    if (e.key === 'profiler-theme') applyTheme(themeEls)
  }, { signal })

  window.addEventListener('profiler:theme-change', ((e: CustomEvent) => {
    if (e.detail?.theme) themeEls.forEach(elem => elem.setAttribute('data-theme', e.detail.theme))
  }) as EventListener, { signal })

  let isCollapsed = storageGet('profiler-toolbar-collapsed') === 'true'

  // The status of the page, for the dot of the collapsed tab: sent by the bar once it has the profile.
  let state: ToolbarState | null = null
  window.addEventListener(TOOLBAR_STATE_EVENT, ((e: CustomEvent<ToolbarState>) => {
    state = e.detail
    syncHandle(toggleEl, isCollapsed, state)
  }) as EventListener, { signal })

  // Sync the handle (label, aria-expanded, tab or handle) with the current state
  syncHandle(toggleEl, isCollapsed, state)
  followBarHeight(el, toggleEl, signal)

  // Fallback: if inline script didn't run (e.g. CSP blocked), hide toolbar now
  if (isCollapsed && !el.style.transform) {
    el.style.animation = 'none'
    el.style.transform = 'translateX(calc(100% + 44px))'
  }

  // After pfIn completes, clear its fill so translateX collapse works without conflict
  if (!isCollapsed) {
    setTimeout(() => { el.style.animation = 'none' }, 400)
  }

  function toggleCollapse(): void {
    const next = !isCollapsed
    isCollapsed = next
    storageSet('profiler-toolbar-collapsed', String(next))
    syncHandle(toggleEl, next, state)

    if (next) {
      el.style.transition = `transform ${ANIM_MS}ms cubic-bezier(0.4,0,0.2,1)`
      el.style.transform = 'translateX(calc(100% + 44px))'
    } else {
      el.style.transition = 'none'
      el.style.transform = 'translateX(calc(100% + 44px))'
      void el.offsetWidth // force reflow so transition applies on next frame
      el.style.transition = `transform ${ANIM_MS}ms cubic-bezier(0.4,0,0.2,1)`
      el.style.transform = 'translateX(0)'
      setTimeout(() => {
        el.style.transform = ''
        el.style.transition = ''
      }, ANIM_MS + 50)
    }
  }

  toggleEl.addEventListener('click', toggleCollapse, { signal })

  document.addEventListener('keydown', (e: KeyboardEvent) => {
    if (isToggleShortcut(e)) {
      e.preventDefault()
      toggleCollapse()
    }
  }, { signal })

  render(
    <QueryClientProvider client={toolbarQueryClient}>
      <ToolbarErrorBoundary>
        <ToolbarMount token={token} />
      </ToolbarErrorBoundary>
    </QueryClientProvider>,
    el
  )
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', mountToolbar)
} else {
  mountToolbar()
}
