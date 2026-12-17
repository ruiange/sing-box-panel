import { lazy, StrictMode, Suspense } from 'react'
import { createRoot } from 'react-dom/client'
import { initializePanelLocation } from './panelRoutes'
import { usePanelSession } from './usePanelSession'

const mode = initializePanelLocation()
document.documentElement.dataset.panelMode = mode

const Panel = mode === 'mobile'
  ? lazy(() => import('./mobile/MobilePanel'))
  : lazy(() => import('./DesktopPanel'))
const PanelLogin = lazy(() => import('./pages/PanelLogin'))

function PanelEntry() {
  // Start the session and title requests while the first view is downloading.
  const session = usePanelSession()
  return (
    <Suspense fallback={<p role="status" style={{ font: '16px system-ui', padding: 16 }}>正在打开面板…</p>}>
      {mode === 'desktop' && session.stage !== 'ready' ? (
        <PanelLogin siteTitle={session.displayTitle} checking={session.stage === 'checking'}
          error={session.loginError} onLogin={session.login} />
      ) : (
        <Panel session={session} />
      )}
    </Suspense>
  )
}

createRoot(document.getElementById('app')!).render(
  <StrictMode><PanelEntry /></StrictMode>,
)
