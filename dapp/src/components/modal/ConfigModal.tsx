import { useState } from 'react'
import { useAccount } from 'wagmi'
import { loadConfig, saveConfig, DEFAULTS, PRESETS, type AppConfig } from '../../libs/config'
import { CONTRACTS } from '../../libs/contracts'
import { Sheet } from './Sheet'
import { clearCache } from '../../libs/eventCache'
import { useThemeContext } from '../../hooks/useThemeContext'
import { useEvents } from '../../hooks/useEvents'

interface ConfigModalProps {
  open: boolean
  onClose: () => void
}

export function ConfigModal({ open, onClose }: ConfigModalProps) {
  if (!open) return null
  return <ConfigModalContent onClose={onClose} />
}

function ConfigModalContent({ onClose }: { onClose: () => void }) {
  const [cfg, setCfg] = useState<AppConfig>(loadConfig)
  const [configError, setConfigError] = useState('')
  const { theme, toggle } = useThemeContext()
  const { events, loading, lastBlock, refetch } = useEvents()
  const { address, chainId } = useAccount()
  const [cacheCleared, setCacheCleared] = useState(false)


  const update = (patch: Partial<AppConfig>) => {
    setCfg(prev => ({ ...prev, ...patch }))
    setConfigError('')
  }

  const validNetwork = () => {
    if (!/^0x[0-9a-fA-F]{40}$/.test(cfg.contractAddress.trim())) {
      setConfigError('The contract is 0x and 40 hex digits.')
      return false
    }
    if (!Number.isSafeInteger(cfg.chainId) || cfg.chainId <= 0
      || (cfg.chainId !== 1 && cfg.chainId !== 31337 && !/^https?:\/\/\S+$/.test(cfg.rpcUrl))) {
      setConfigError('Set a valid chain ID and HTTP RPC endpoint for custom networks.')
      return false
    }
    return true
  }

  // Chain/RPC/contract changes rebuild the wagmi config at module load, so applying always
  // reloads. A silent "Save" that leaves the old client running is what makes switching look
  // broken; there is one apply path.
  const applyConfig = () => {
    if (!validNetwork()) return
    // pasted values come with spaces around them, and one in the address reads as "no contract"
    saveConfig({ ...cfg, contractAddress: cfg.contractAddress.trim(), rpcUrl: cfg.rpcUrl.trim(), explorerUrl: cfg.explorerUrl.trim() })
    window.location.reload()
  }

  // Reset fills the form with the defaults and nothing more: like every other change here it is written,
  // and the page reloaded onto it, by Apply. Closing the dialog instead leaves everything as it was.
  const handleReset = () => {
    setCfg({ ...DEFAULTS })
    setConfigError('')
  }

  const applyPreset = (name: string) => {
    const preset = PRESETS[name]
    if (preset) setCfg(prev => ({ ...prev, ...preset }))
  }

  const isAnvil = cfg.chainId === 31337
  const isMainnet = cfg.chainId === 1

  const saved = loadConfig()
  const changed = JSON.stringify(saved) !== JSON.stringify({ ...saved, ...cfg })
  const network = isMainnet ? 'mainnet' : isAnvil ? 'anvil' : 'custom'

  return (
    <Sheet title="Settings" onClose={onClose}>
      <p className="sheet-label">Theme</p>
      <div className="seg" role="radiogroup" aria-label="Theme">
        {(['light', 'dark'] as const).map((t) => (
          <button key={t} type="button" role="radio" aria-checked={theme === t} className={theme === t ? 'on' : ''} onClick={() => { if (theme !== t) toggle() }}>
            {t === 'light' ? 'Light' : 'Dark'}
          </button>
        ))}
      </div>

      <p className="sheet-label">Network</p>
      <div className="seg" role="radiogroup" aria-label="Network">
        <button type="button" role="radio" aria-checked={network === 'mainnet'} className={network === 'mainnet' ? 'on' : ''} onClick={() => applyPreset('mainnet')}>Mainnet</button>
        <button type="button" role="radio" aria-checked={network === 'anvil'} className={network === 'anvil' ? 'on' : ''} onClick={() => applyPreset('anvil')}>Anvil (local)</button>
        <button type="button" role="radio" aria-checked={network === 'custom'} className={network === 'custom' ? 'on' : ''} disabled>Custom</button>
      </div>
      <dl className="bill">
        <div><dt>Chain</dt><dd>{cfg.chainId}</dd></div>
        <div><dt>Contract</dt><dd>{cfg.contractAddress && !/^0x0{40}$/.test(cfg.contractAddress) ? `${cfg.contractAddress.slice(0, 10)}…${cfg.contractAddress.slice(-6)}` : 'not set'}</dd></div>
      </dl>

      <details>
        <summary>Advanced</summary>
        <div className="sheet-fields">
          <label>Chain ID<input type="number" value={cfg.chainId} onChange={e => update({ chainId: Number(e.target.value) || 1 })} /></label>
          <label>RPC endpoint<input type="text" value={cfg.rpcUrl} onChange={e => update({ rpcUrl: e.target.value })} placeholder="the default public ones" /></label>
          <label>Explorer<input type="text" value={cfg.explorerUrl} onChange={e => update({ explorerUrl: e.target.value })} placeholder="https://etherscan.io" /></label>
          <label>Contract<input type="text" value={cfg.contractAddress} onChange={e => update({ contractAddress: e.target.value })} placeholder="0x…" /></label>
          <button type="button" className="sheet-alt" onClick={handleReset}>Reset to defaults</button>
        </div>
      </details>

      {address && chainId !== cfg.chainId && <div className="sheet-msg warn">Your wallet is on chain {chainId}. After applying, switch it to {cfg.chainId} from the banner at the top.</div>}
      {configError && <div className="sheet-msg bad" role="alert">{configError}</div>}
      <button type="button" className="sheet-go" onClick={applyConfig} disabled={!changed}>{changed ? 'Apply and reload' : 'No changes'}</button>

      <details>
        <summary>Event indexer</summary>
        <div className="sheet-fields">
        <dl className="bill">
          <div><dt>Events cached</dt><dd>{loading ? '…' : events.length.toLocaleString()}</dd></div>
          <div><dt>Last block</dt><dd>{loading ? '…' : lastBlock > 0 ? lastBlock.toLocaleString() : '—'}</dd></div>
        </dl>
        {address ? (
          <div className="sheet-row">
            <button type="button" className="secondary" onClick={() => refetch()} disabled={loading}>{loading ? 'Indexing…' : 'Re-index'}</button>
            <button type="button" className="secondary" onClick={() => { if (address && chainId) { clearCache(address, chainId, CONTRACTS.ProquintNFT); setCacheCleared(true); refetch(); setTimeout(() => setCacheCleared(false), 2000) } }}>
              {cacheCleared ? 'Cleared' : 'Clear cache'}
            </button>
          </div>
        ) : <p className="claim-hint">Connect a wallet to see what is indexed for it.</p>}
        </div>
      </details>
    </Sheet>
  )
}
