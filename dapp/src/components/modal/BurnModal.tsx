import { useState } from 'react'
import { useAccount, useReadContract, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { formatEther } from 'viem'
import { txHashStyle } from '../utils/styles'
import { explorerTxUrl } from '../../libs/config'
import { REGISTRAR_ABI } from '../../libs/abi/ERC721ABI'
import { CONTRACTS } from '../../libs/contracts'

interface BurnModalProps {
  open: boolean
  onClose: () => void
  nameId: `0x${string}`
  proquintName: string
}

export function BurnModal({ open, onClose, nameId, proquintName }: BurnModalProps) {
  if (!open) return null
  return <BurnModalContent onClose={onClose} nameId={nameId} proquintName={proquintName} />
}

function BurnModalContent({ onClose, nameId, proquintName }: Omit<BurnModalProps, 'open'>) {
  const [error, setError] = useState<string | null>(null)

  const { address } = useAccount()
  const { data: refund } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: REGISTRAR_ABI,
    functionName: 'refundQuote',
    args: [nameId],
  })
  const { writeContract, data: hash, isPending, error: writeError } = useWriteContract()
  const { isSuccess } = useWaitForTransactionReceipt({
    hash,
  })

  const handleConfirm = () => {
    if (!address) {
      setError('Wallet not connected')
      return
    }
    setError(null)

    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: REGISTRAR_ABI,
      functionName: 'burn',
      args: [nameId],
    })
  }

  const overlayStyles: React.CSSProperties = {
    position: 'fixed',
    top: 0,
    left: 0,
    right: 0,
    bottom: 0,
    backgroundColor: 'rgba(0, 0, 0, 0.7)',
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'center',
    zIndex: 1000,
    padding: '1rem',
  }

  const modalStyles: React.CSSProperties = {
    backgroundColor: 'var(--surface)',
    borderRadius: '12px',
    padding: '1.5rem',
    maxWidth: '480px',
    width: '100%',
    boxShadow: '0 8px 32px rgba(0, 0, 0, 0.3)',
  }

  const cardStyle: React.CSSProperties = {
    padding: '1rem',
    backgroundColor: 'var(--bg)',
    borderRadius: '8px',
    border: '1px solid var(--border)',
    marginBottom: '1rem',
  }

  const errorStyles: React.CSSProperties = {
    padding: '0.75rem',
    backgroundColor: 'color-mix(in srgb, var(--danger) 10%, transparent)',
    border: '1px solid color-mix(in srgb, var(--danger) 30%, transparent)',
    borderRadius: '6px',
    color: 'var(--danger)',
    fontSize: '0.85rem',
    marginBottom: '1rem',
  }

  return (
    <div style={overlayStyles}>
      <div style={modalStyles}>
        <div style={{ textAlign: 'center', marginBottom: '1.25rem' }}>
          <div style={{ fontSize: '0.75rem', fontWeight: 600, color: 'var(--danger)', letterSpacing: '0.08em', textTransform: 'uppercase', marginBottom: '0.35rem' }}>
            Burn Reserve Name
          </div>
          <h2 style={{ fontSize: '1.25rem', fontWeight: 700, margin: '0', color: 'var(--text)' }}>
            Burn Reserve
          </h2>
        </div>

        <div style={{ ...cardStyle, textAlign: 'center' }}>
          <div style={{ fontSize: '0.9rem', fontWeight: 600, color: 'var(--text)', marginBottom: '0.5rem' }}>
            {proquintName.toUpperCase()}
          </div>
          <div style={{ fontSize: '0.75rem', color: 'var(--text-dim)' }}>
            {nameId}
          </div>
        </div>

        <div style={{
          padding: '0.75rem',
          marginBottom: '1rem',
          backgroundColor: 'var(--bg)',
          borderRadius: '6px',
          border: '1px solid var(--border)',
          fontSize: '0.85rem',
          color: 'var(--text-dim)',
          lineHeight: 1.5,
        }}>
          <strong>Burning a reserve name:</strong> this burns the token and pays the
          current quote from the contract balance — remaining base days, at least 30 days
          of base rent (may be lower if the treasury was already withdrawn).
          {refund !== undefined && <> Current quote: {formatEther(refund)} ETH.</>}
          It only works on reserves (not your primary); to burn a primary, clear the primary flag first.
          You give up grace and renewal rights. The name waits 15 days, then enters a
          65-day premium registration window before becoming freely available.
          Burns are only allowed while the name is active (or already fully free) — during
          grace/premium it must ride out the lifecycle.
        </div>

        {(error || writeError) && (
          <div style={errorStyles}>{error || writeError?.message}</div>
        )}

        {hash && (
          <div style={{
            marginBottom: '1rem', padding: '0.75rem',
            backgroundColor: 'var(--bg)', borderRadius: '6px',
            border: '1px solid var(--border)', textAlign: 'center',
          }}>
            {isSuccess ? (
              <div style={{ color: 'var(--success)', fontWeight: 600, fontSize: '0.9rem' }}>
                Reserve Burned
              </div>
            ) : (
              <div style={{ color: 'var(--text-dim)', fontSize: '0.85rem' }}>Confirming…</div>
            )}
            {explorerTxUrl(hash) ? (
              <a href={explorerTxUrl(hash)} target="_blank" rel="noopener noreferrer" style={txHashStyle}>
                {hash}
              </a>
            ) : (
              <div style={txHashStyle}>{hash}</div>
            )}
          </div>
        )}

        <div style={{ display: 'flex', gap: '0.75rem' }}>
          <button className="secondary" onClick={onClose} disabled={isPending} style={{ flex: 1 }}>
            Cancel
          </button>
          <button
            onClick={handleConfirm}
            style={{ flex: 1, backgroundColor: 'var(--danger)', color: '#fff' }}
            disabled={isPending || !!hash}
          >
            {isPending ? 'Processing…' : 'Burn'}
          </button>
        </div>
      </div>
    </div>
  )
}
