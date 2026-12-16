import { useCallback, useMemo, useState } from 'react'
import { useAccount, usePublicClient, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { AddressInput } from '../utils/AddressInput'
import { monoStyle, txHashStyle } from '../utils/styles'
import { CONTRACTS } from '../../libs/contracts'
import { explorerTxUrl } from '../../libs/config'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'

interface TransferModalProps {
  open: boolean
  onClose: () => void
  nameId: `0x${string}`
  onBurnRequest?: () => void
  proquintName?: string
  expiryTimestamp?: bigint | number | null
}

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000'

export function TransferModal({ open, onClose, nameId, onBurnRequest, proquintName, expiryTimestamp }: TransferModalProps) {
  if (!open) return null
  return <TransferModalContent onClose={onClose} nameId={nameId} onBurnRequest={onBurnRequest} proquintName={proquintName} expiryTimestamp={expiryTimestamp} />
}

function TransferModalContent({ onClose, nameId, onBurnRequest, proquintName, expiryTimestamp }: Omit<TransferModalProps, 'open'>) {
  const [inputValue, setInputValue] = useState('')
  const [resolvedAddress, setResolvedAddress] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [feeWarning, setFeeWarning] = useState<string | null>(null)
  const onAddressChange = useCallback((value: string) => {
    setInputValue(value)
    setFeeWarning(null)
  }, [])
  const onResolvedChange = useCallback((value: string | null) => {
    setResolvedAddress(value)
    setFeeWarning(null)
  }, [])
  
  const { address } = useAccount()
  const client = usePublicClient()
  const { writeContract, data: hash, isPending, error: writeError } = useWriteContract()
  const { isSuccess } = useWaitForTransactionReceipt({
    hash,
  })

  const target = useMemo(() => (resolvedAddress || inputValue).trim(), [resolvedAddress, inputValue])

  const normalizedTarget = useMemo(() => {
    if (!target) return null
    const lower = target.toLowerCase()
    if (/^0x[0-9a-f]{40}$/.test(lower)) {
      return lower as `0x${string}`
    }
    return null
  }, [target])

  const isZeroAddress = normalizedTarget === ZERO_ADDRESS

  const formattedExpiry = useMemo(() => {
    if (!expiryTimestamp) return 'Not set'
    const numericValue = typeof expiryTimestamp === 'bigint'
      ? Number(expiryTimestamp)
      : expiryTimestamp
    if (!numericValue || Number.isNaN(numericValue)) return 'Not set'
    const date = new Date(numericValue * 1000)
    return date.toLocaleString('en-US', {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
      hour: '2-digit',
      minute: '2-digit',
    })
  }, [expiryTimestamp])

  const handleConfirm = async () => {
    if (!normalizedTarget) {
      setError('Enter a valid address, ENS name, or proquint owner')
      return
    }

    if (!address) {
      setError('Wallet not connected')
      return
    }

    if (isZeroAddress) {
      if (!onBurnRequest) {
        setError('Transfers to the zero address are not supported — burn via Burn instead')
        return
      }
      onClose()
      onBurnRequest()
      return
    }

    if (normalizedTarget === address.toLowerCase()) {
      setError('Self-transfers are not allowed. Choose another recipient.')
      return
    }

    setError(null)
    
    try {
      if (!client) throw new Error('RPC unavailable')
      if (normalizedTarget !== address.toLowerCase()) {
        const [rawExpiry, receiverBalance, block] = await Promise.all([
          client.readContract({
            address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI,
            functionName: 'expiry', args: [BigInt(nameId)],
          }),
          client.readContract({
            address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI,
            functionName: 'balanceOf', args: [normalizedTarget],
          }),
          client.getBlock(),
        ])
        const count = BigInt(receiverBalance as bigint) + 1n
        const fee = count < 12n ? 7n * 86400n : count * 86400n
        const expiry = BigInt(rawExpiry as bigint)
        if (expiry <= block.timestamp) {
          throw new Error('This name is no longer active.')
        }
        if (expiry < fee) {
          throw new Error('Transfer time fee exceeds the stored expiry; the contract would revert.')
        }
        if (expiry - fee <= block.timestamp && !feeWarning) {
          setFeeWarning('The receiver-side fee puts this name in grace immediately. Click Transfer again to confirm.')
          return
        }
      }
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: PROQUINT_ABI,
        functionName: 'safeTransferFrom',
        args: [address, normalizedTarget, BigInt(nameId)],
      })
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to initiate transfer')
    }
  }

  return (
    <div style={overlayStyles}>
      <div style={modalStyles}>
        <div style={{ textAlign: 'center', marginBottom: '1.25rem' }}>
          <div style={{ fontSize: '0.75rem', fontWeight: 600, color: 'var(--accent)', letterSpacing: '0.08em', textTransform: 'uppercase', marginBottom: '0.35rem' }}>
            Transfer
          </div>
          <h2 style={{ fontSize: '1.25rem', fontWeight: 700, margin: '0', color: 'var(--text)', textTransform: 'uppercase', ...monoStyle }}>
            {proquintName ?? 'Name'}
          </h2>
          <div style={{ ...monoStyle, fontSize: '0.8rem', color: 'var(--text-dim)', marginTop: '0.25rem' }}>
            Expires {formattedExpiry}
          </div>
        </div>

        <div style={{
          padding: '0.75rem', marginBottom: '1rem',
          backgroundColor: 'var(--bg)', borderRadius: '6px',
          border: '1px solid var(--border)',
          fontSize: '0.85rem', color: 'var(--text-dim)', lineHeight: 1.5, textAlign: 'center',
        }}>
          Transfers this name to another address.
          <span style={{ color: 'var(--warning)' }}> A time fee</span> is deducted from expiry
          (flat 7d under 12 owned IDs; +1d per ID above, capped at 255d).
          Primary names are locked — clear the primary flag first.
        </div>

        <div style={{ marginBottom: '1rem' }}>
          <AddressInput
            value={inputValue}
            onChange={onAddressChange}
            placeholder="0x... / ethereum.eth / CVCVC-CVCVC"
            showHelperText={false}
            onResolvedChange={onResolvedChange}
            showResolvedSummary={false}
          />
        </div>

        {resolvedAddress && (
          <div style={resolvedStyles}>
            Resolved: <span>{resolvedAddress}</span>
          </div>
        )}

        {isZeroAddress && (
          <div style={warningStyles}>
            This will permanently burn the name instead of transferring.
          </div>
        )}

        {(error || writeError) && (
          <div style={errorStyles}>{error || writeError?.message}</div>
        )}
        {feeWarning && <div style={warningStyles}>{feeWarning}</div>}

        {hash && (
          <div style={{
            marginBottom: '1rem', padding: '0.75rem',
            backgroundColor: 'var(--bg)', borderRadius: '6px',
            border: '1px solid var(--border)', textAlign: 'center',
          }}>
            {isSuccess ? (
              <div style={{ color: 'var(--success)', fontWeight: 600, fontSize: '0.9rem' }}>Transfer complete</div>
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
          {isSuccess ? (
            <button onClick={onClose} style={{ flex: 1 }}>Close</button>
          ) : (
            <>
              <button className="secondary" onClick={onClose} style={{ flex: 1 }} disabled={isPending}>
                Cancel
              </button>
              <button onClick={handleConfirm} style={{ flex: 1 }} disabled={isPending || !!hash}>
                {isPending ? 'Processing…' : isZeroAddress ? 'Burn Instead' : 'Transfer'}
              </button>
            </>
          )}
        </div>

        {!hash && onBurnRequest && (
          <div style={{ textAlign: 'center', marginTop: '0.75rem' }}>
            <button
              type="button"
              onClick={() => { onClose(); onBurnRequest() }}
              style={{ padding: 0, border: 'none', background: 'none', color: 'var(--text-dim)', fontSize: '0.8rem', cursor: 'pointer', textDecoration: 'underline' }}
            >
              Burn instead?
            </button>
          </div>
        )}
      </div>
    </div>
  )
}

const overlayStyles: React.CSSProperties = {
  position: 'fixed',
  inset: 0,
  backgroundColor: 'rgba(0, 0, 0, 0.75)',
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  padding: '1rem',
  zIndex: 1100,
}

const modalStyles: React.CSSProperties = {
  backgroundColor: 'var(--surface)',
  borderRadius: '8px',
  padding: '2rem',
  width: '100%',
  maxWidth: '520px',
  boxShadow: '0 25px 80px rgba(0, 0, 0, 0.5)',
  border: '1px solid var(--border)',
}

const resolvedStyles: React.CSSProperties = {
  ...monoStyle,
  fontSize: '0.85rem',
  color: 'var(--primary)',
}

const warningStyles: React.CSSProperties = {
  marginTop: '0.75rem',
  padding: '0.75rem',
  borderRadius: '6px',
  backgroundColor: 'color-mix(in srgb, var(--warning) 10%, transparent)',
  border: '1px solid color-mix(in srgb, var(--warning) 30%, transparent)',
  fontSize: '0.9rem',
  lineHeight: 1.4,
}

const errorStyles: React.CSSProperties = {
  marginTop: '0.75rem',
  padding: '0.75rem',
  borderRadius: '6px',
  backgroundColor: 'color-mix(in srgb, var(--danger) 10%, transparent)',
  border: '1px solid color-mix(in srgb, var(--danger) 30%, transparent)',
  color: 'var(--danger)',
  fontSize: '0.9rem',
}
