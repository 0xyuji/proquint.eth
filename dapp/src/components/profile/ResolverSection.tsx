import { useEffect, useState } from 'react'
import { isAddress } from 'viem'
import { usePublicClient, useReadContract, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { CONTRACTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { monoStyle } from '../utils/styles'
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

  const { writeContract, data: hash, isPending } = useWriteContract()
  const { isSuccess } = useWaitForTransactionReceipt({ hash })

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

  return (
    <div style={{
      marginTop: '1.25rem', padding: '1rem', border: '1px solid var(--border)',
      borderRadius: '6px', background: 'var(--bg-secondary)',
    }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'baseline', gap: '0.75rem', flexWrap: 'wrap' }}>
        <strong style={{ fontSize: '0.9rem' }}>Resolver</strong>
        <span style={{ fontSize: '0.72rem', color: 'var(--text-dim)' }}>
          {hasCustom ? 'Custom pointer' : 'Using default resolver'}
        </span>
      </div>

      <div style={{ ...monoStyle, fontSize: '0.78rem', marginTop: '0.5rem', wordBreak: 'break-all' }}>
        {effective && effective !== '0x0000000000000000000000000000000000000000' ? (
          resolverLink ? (
            <a href={resolverLink} target="_blank" rel="noopener noreferrer" style={{ color: 'var(--accent)' }}>
              {effective}
            </a>
          ) : effective
        ) : (
          <span style={{ color: 'var(--text-dim)' }}>No resolver configured</span>
        )}
      </div>

      {isOwner && (
        <>
          <div style={{ display: 'flex', gap: '0.5rem', marginTop: '0.75rem', flexWrap: 'wrap' }}>
            <input
              value={custom}
              onChange={(e) => { setCustom(e.target.value); setError(null) }}
              placeholder="0x… resolver address"
              style={{ ...monoStyle, flex: '1 1 220px', minWidth: 0, padding: '0.5rem 0.65rem', fontSize: '0.8rem' }}
            />
            <button onClick={applyCustom} disabled={isPending || checking} style={{ padding: '0.5rem 0.75rem', fontSize: '0.8rem' }}>
              {checking ? 'Checking…' : isPending ? 'Setting…' : 'Set custom'}
            </button>
            <button
              className="secondary"
              onClick={() => setResolver('0x0000000000000000000000000000000000000000')}
              disabled={isPending || !hasCustom}
              style={{ padding: '0.5rem 0.75rem', fontSize: '0.8rem' }}
            >
              Use default
            </button>
          </div>
          <div style={{ fontSize: '0.72rem', color: 'var(--text-dim)', marginTop: '0.5rem', lineHeight: 1.5 }}>
            Default is <span style={monoStyle}>{defaultResolver || 'not set'}</span>. Resolver changes are
            only allowed while the name is live; a reclaim or premium re-registration clears a custom pointer.
          </div>
          {error && <div style={{ color: 'var(--danger)', fontSize: '0.78rem', marginTop: '0.5rem' }}>{error}</div>}
          {hash && (
            <div style={{ fontSize: '0.75rem', color: isSuccess ? 'var(--success)' : 'var(--text-dim)', marginTop: '0.5rem' }}>
              {isSuccess ? 'Resolver updated.' : 'Confirming resolver update…'}
            </div>
          )}
        </>
      )}
    </div>
  )
}
