import { BrowserRouter, Routes, Route, Navigate, Link, useParams, useSearchParams } from 'react-router-dom'
import { useState } from 'react'
import { HomePage } from './components/home/HomePage'
import { NamePage } from './components/name/NamePage'
import { AddressPage } from './components/name/AddressPage'
import { TopBar } from './components/shell/TopBar'
import { GlyphBackdrop } from './components/shell/GlyphBackdrop'
import { useAccount, useChainId } from 'wagmi'
import { isValidCVCVC, bytes4ToProquint } from './libs/proquint'
import { loadPendingReveal } from './libs/commitment'
import { CONTRACTS } from './libs/contracts'
import { DocsPage } from './components/DocsPage'
import { ConfigModal } from './components/modal/ConfigModal'
import { Footer } from './components/Footer'
import { EventIndexerProvider } from './hooks/EventIndexerContext'
import { NetworkGuard } from './components/utils/NetworkGuard'
import './App.css'

/**
 * /register is no longer a page: a name is claimed on its own page, so /register?name=x goes there. Bare
 * /register used to bring back a reservation in progress, so it goes to the name this wallet has one
 * waiting for, if any.
 */
function RegisterRedirect() {
  const [params] = useSearchParams()
  const { address, status } = useAccount()
  const chainId = useChainId()
  const name = (params.get('name') ?? '').toLowerCase()
  if (isValidCVCVC(name)) return <Navigate to={`/${name}`} replace />
  if (status === 'connecting' || status === 'reconnecting') return null
  const pending = address ? loadPendingReveal(chainId, CONTRACTS.ProquintNFT, address) : null
  const waiting = pending ? bytes4ToProquint(`0x${pending.data.data.slice(4, 12)}` as `0x${string}`).toLowerCase() : null
  return <Navigate to={waiting ? `/${waiting}` : '/'} replace />
}

/** /:param is a name's page when it is shaped like a name, and an address's page otherwise. */
function ParamRoute() {
  const { param = '' } = useParams<{ param: string }>()
  // keyed by the name or address, so one page's dialogs, claim and list never carry over to the next
  if (/^[a-z]{5}-[a-z]{5}$/i.test(param)) return <NamePage key={param.toLowerCase()} />
  // a bare ID, or a name written without its dash, is a name: go to its page
  if (/^0x[0-9a-f]{8}$/i.test(param)) return <Navigate to={`/${bytes4ToProquint(param.toLowerCase() as `0x${string}`)}`} replace />
  if (/^[a-z]{10}$/i.test(param) && isValidCVCVC(`${param.slice(0, 5)}-${param.slice(5)}`.toLowerCase())) return <Navigate to={`/${param.slice(0, 5)}-${param.slice(5)}`.toLowerCase()} replace />
  return <AddressPage key={param.toLowerCase()} />
}

/** Anything else: a path this app does not have. */
function NotFound() {
  return (
    <div className="container namepage">
      <div className="card np-card np-empty">
        <p className="np-title">Page not found</p>
        <p className="np-lead">There is nothing at this address.</p>
        <Link className="np-link" to="/">Search →</Link>
      </div>
    </div>
  )
}

function AppContent() {
  const [configOpen, setConfigOpen] = useState(false)

  return (
    <div className="app">
      <GlyphBackdrop />
      <TopBar onSettings={() => setConfigOpen(true)} />

      <div className="stage">
        <NetworkGuard />
        <main>
          <Routes>
            <Route path="/" element={<HomePage />} />
            <Route path="/register" element={<RegisterRedirect />} />
            <Route path="/extend" element={<Navigate to="/" replace />} />
            <Route path="/profile" element={<AddressPage mine />} />
            <Route path="/docs" element={<DocsPage />} />
            <Route path="/:param" element={<ParamRoute />} />
            <Route path="*" element={<NotFound />} />
          </Routes>
        </main>
        <Footer />
      </div>

      <ConfigModal open={configOpen} onClose={() => setConfigOpen(false)} />
    </div>
  )
}

function App() {
  return (
    <BrowserRouter>
      <EventIndexerProvider>
        <AppContent />
      </EventIndexerProvider>
    </BrowserRouter>
  )
}

export default App
