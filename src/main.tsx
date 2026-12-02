import { Component, StrictMode, lazy, Suspense, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { configured, gameCode } from './lib/api'
import './styles.css'

const Play = lazy(() => import('./views/Play'))
const Tv = lazy(() => import('./views/Tv'))
const Host = lazy(() => import('./views/Host'))

function App() {
  if (!configured) {
    return (
      <main className="phone center">
        <h1 className="display">Not configured</h1>
        <p className="muted">Set VITE_SUPABASE_URL and VITE_SUPABASE_KEY, then rebuild.</p>
      </main>
    )
  }
  const path = window.location.pathname.replace(/\/+$/, '')
  if (path === '/tv') return <Tv />
  if (path === '/host') return <Host />
  if (path === '/play') return <Play />
  const g = encodeURIComponent(gameCode())
  return (
    <main className="phone center">
      <h1 className="display">Friendsmas Quiz</h1>
      <a className="btn primary big" href={`/play?g=${g}`}>Play</a>
      <a className="btn" href={`/tv?g=${g}`}>TV screen</a>
      <a className="btn" href={`/host?g=${g}`}>Host remote</a>
    </main>
  )
}

/** If a screen crashes, offer a reload instead of a blank page. Reloading always lands back in the right place. */
class Recover extends Component<{ children: ReactNode }, { broken: boolean }> {
  state = { broken: false }
  static getDerivedStateFromError() {
    return { broken: true }
  }
  render() {
    if (!this.state.broken) return this.props.children
    return (
      <main className="phone center">
        <h1 className="display">Something went wrong</h1>
        <button className="btn primary big" onClick={() => window.location.reload()}>
          Tap to reload
        </button>
      </main>
    )
  }
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <Recover>
      <Suspense fallback={null}>
        <App />
      </Suspense>
    </Recover>
  </StrictMode>,
)
