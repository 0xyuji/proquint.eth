import { useState } from 'react'
import { useAccount, useConnectorClient, useSwitchChain } from 'wagmi'
import { loadConfig } from '../../libs/config'

/**
 * Keeps the wallet on the chain the app is configured for.
 * wagmi only exposes the configured chain, so a connected wallet on another chain leaves
 * reads/writes pointing at the wrong network. Show an explicit switch action instead of
 * silently reading the wrong deployment.
 */
export function NetworkGuard() {
  const { chainId: walletChainId, isConnected } = useAccount()
  const { switchChainAsync } = useSwitchChain()
  const { data: client } = useConnectorClient()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const cfg = loadConfig()
  const target = cfg.chainId
  if (!isConnected || walletChainId === target) return null

  const chainLabel = target === 31337 ? 'Anvil' : target === 1 ? 'Mainnet' : `Chain ${target}`

  const switchNetwork = async () => {
    setBusy(true)
    setError(null)
    try {
      await switchChainAsync({ chainId: target })
    } catch (err) {
      // 4902: the wallet does not know this chain yet (custom/local networks).
      const code = (err as { code?: number; cause?: { code?: number } })?.code
        ?? (err as { cause?: { code?: number } })?.cause?.code
      if (target !== 1 && code === 4902 && client) {
        try {
          await client.request({
            method: 'wallet_addEthereumChain',
            params: [{
              chainId: `0x${target.toString(16)}`,
              chainName: chainLabel,
              rpcUrls: cfg.rpcUrl ? [cfg.rpcUrl] : [],
              nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
            }],
          })
          await switchChainAsync({ chainId: target })
        } catch (addErr) {
          setError(addErr instanceof Error ? addErr.message : 'Could not add the network')
        }
      } else {
        setError(err instanceof Error ? err.message : 'Could not switch network')
      }
    } finally {
      setBusy(false)
    }
  }

  return (
    <div
      role="alert"
      style={{
        display: 'flex', flexWrap: 'wrap', alignItems: 'center', justifyContent: 'center',
        gap: '0.75rem', padding: '0.65rem 1rem', fontSize: '0.85rem',
        background: 'color-mix(in srgb, var(--warning) 12%, var(--surface))',
        borderBottom: '1px solid color-mix(in srgb, var(--warning) 35%, var(--border))',
      }}
    >
      <span>
        Wallet is on chain {walletChainId ?? 'unknown'}; this app reads and writes {chainLabel} ({target}).
      </span>
      <button onClick={switchNetwork} disabled={busy} style={{ padding: '0.35rem 0.75rem', fontSize: '0.8rem' }}>
        {busy ? 'Switching…' : `Switch to ${chainLabel}`}
      </button>
      {error && <span style={{ color: 'var(--danger)' }}>{error}</span>}
    </div>
  )
}
