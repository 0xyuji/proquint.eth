import { useEffect, useState } from 'react'
import { isAddress } from 'viem'
import { usePublicClient, useReadContract } from 'wagmi'
import { useTx } from '../../hooks/useTx'
import { CONTRACTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { explorerAddressUrl } from '../../libs/config'

interface ResolverSectionProps {
  nameId: `0x${string}`
  isOwner: boolean
}

/**
 * Per-name resolver pointer. `0` means "follow the live defaultResolver"; it is not a
 * snapshot, so changing the default updates every name that has no custom pointer.
 * Reclaiming or premium re-registering a name clears the custom pointer.
 */
export function ResolverSection({ nameId, isOwner }: ResolverSectionProps) {
  const [custom, setCustom] = useState('')
  const [error, setError] = useState<string | null>(null)
  const [checking, setChecking] = useState(false)
  const publicClient = usePublicClient()

  const { data: effective, refetch: refetchEffective } = useReadContract({
    address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI,
    functionName: 'resolverOfId', args: [nameId],
  })
  const { data: defaultResolver } = useReadContract({
    address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI,
    functionName: 'defaultResolver',
  })
  const { data: storedResolver, refetch: refetchStored } = useReadContract({
    address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI,
    functionName: 'resolver',
    args: [BigInt(parseInt(nameId.slice(2), 16))],
  })

  const { writeContract, state: tx, busy } = useTx() // idle, wallet, confirming, success or failed
  const isPending = tx.kind === 'wallet'
  const isSuccess = tx.kind === 'success'

  useEffect(() => {
    if (!isSuccess) return
    void refetchEffective()
    void refetchStored()
  }, [isSuccess, refetchEffective, refetchStored])

  const setResolver = (value: `0x${string}`) => {
    setError(null)
    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: PROQUINT_ABI,
      functionName: 'setResolverForId',
      args: [nameId, value],
    })
  }

  const applyCustom = async () => {
    if (!isAddress(custom)) {
      setError('Enter a valid resolver address.')
      return
    }
    if (!publicClient) {
      setError('No RPC connection.')
      return
    }
    setChecking(true)
    try {
      const code = await publicClient.getBytecode({ address: custom })
      if (!code || code === '0x') {
        setError('That address has no contract code; it cannot serve resolver reads.')
        return
      }
      setResolver(custom)
    } catch {
      setError('Could not verify the resolver contract.')
    } finally {
      setChecking(false)
    }
  }

  const hasCustom = !!storedResolver && storedResolver !== '0x0000000000000000000000000000000000000000'
  const resolverLink = effective ? explorerAddressUrl(effective) : ''

  const shown = effective && effective !== '0x0000000000000000000000000000000000000000' ? effective : null

  return (
    <div className="records" data-state={tx.kind}>
      <div className="rec-row">
        <span className="rec-k">Resolver</span>
        <span className="rec-v">
          {shown ? (resolverLink ? <a href={resolverLink} target="_blank" rel="noopener noreferrer">{shown}</a> : shown) : <i>None set</i>}
        </span>
        <span className="pill">{hasCustom ? 'Custom' : 'Default'}</span>
      </div>
      <p className="rec-note">The resolver holds this name's records: the addresses and text it points to.</p>

      {isOwner && (
        <details className="rec-more">
          <summary>Use another resolver</summary>
          <div className="rec-form">
            <input value={custom} onChange={(e) => { setCustom(e.target.value); setError(null) }} placeholder="0x… resolver contract" aria-label="Resolver address" />
            <button type="button" onClick={applyCustom} disabled={busy || checking}>{checking ? 'Checking…' : isPending ? 'Confirm in your wallet' : tx.kind === 'confirming' ? 'Setting…' : 'Set'}</button>
            <button type="button" className="secondary" onClick={() => setResolver('0x0000000000000000000000000000000000000000')} disabled={busy || !hasCustom}>Use default</button>
          </div>
          <p className="rec-note">The default is <code>{defaultResolver || 'not set'}</code>. A resolver can be changed only while the name is live; a reclaim or a premium claim puts the default back.</p>
          {error && <p className="rec-err">{error}</p>}
          {tx.kind === 'confirming' && <p className="rec-note">Confirming…</p>}
          {isSuccess && <p className="rec-note">Resolver updated.</p>}
          {tx.kind === 'failed' && <p className="rec-err" role="alert">{tx.message}</p>}
        </details>
      )}
    </div>
  )
}
