import { useCallback, useMemo, useRef, useState } from 'react'
import { useAccount, usePublicClient } from 'wagmi'
import { useTx } from '../../hooks/useTx'
import { AddressInput } from '../utils/AddressInput'
import { Sheet } from './Sheet'
import { NameMark } from '../name/parts'
import { CONTRACTS } from '../../libs/contracts'
import { TxRef } from '../utils/TxRef'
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
  const { writeContract, hash, state: tx, busy } = useTx() // idle, wallet, confirming, success or failed
  const isPending = tx.kind === 'wallet'
  const isSuccess = tx.kind === 'success'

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

  // the checks before sending take a moment: a second click in that moment must not send a second transfer
  const sending = useRef(false)
  const handleConfirm = async () => {
    if (sending.current) return
    sending.current = true
    try { await confirm() } finally { sending.current = false }
  }
  const confirm = async () => {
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

  const pq = proquintName ? proquintName.toLowerCase() : null

  return (
    <Sheet kicker="Transfer" label={pq ? `Transfer ${pq}` : 'Transfer'} title={pq ? <NameMark name={pq} size="md" /> : 'Transfer'} onClose={onClose} locked={tx.kind === 'wallet'} state={tx.kind}>
      <p className="sheet-lead">Send it to another address. It expires {formattedExpiry} now.</p>

      <p className="sheet-label">To</p>
      <div className="addr-in">
        <AddressInput
          value={inputValue}
          onChange={onAddressChange}
          placeholder="0x…, name.eth or cvcvc-cvcvc"
          showHelperText={false}
          onResolvedChange={onResolvedChange}
          showResolvedSummary={false}
        />
      </div>
      {resolvedAddress && resolvedAddress.toLowerCase() !== inputValue.trim().toLowerCase() && (
        <div className="sheet-msg"><span>Goes to</span><code className="np-id">{resolvedAddress}</code></div>
      )}

      <ul className="sheet-list">
        <li>It arrives with 7 days less on it, or a day less per name they hold once they hold 12 or more (255 at most).</li>
        <li>It arrives as a reserve. Your primary name cannot be sent until you clear it.</li>
      </ul>

      {isZeroAddress && <div className="sheet-msg warn">That is the zero address: this would burn the name, not send it.</div>}
      {feeWarning && <div className="sheet-msg warn">{feeWarning}</div>}
      {(error || tx.kind === 'failed') && <div className="sheet-msg bad" role="alert">{error || (tx.kind === 'failed' ? tx.message : '')}</div>}
      {tx.kind === 'confirming' && hash && <div className="sheet-msg"><span className="spinner" aria-hidden="true" />Sending…<TxRef hash={hash} /></div>}
      {isSuccess && <div className="sheet-msg ok">Sent.<TxRef hash={hash} /></div>}

      {isSuccess
        ? <button type="button" className="sheet-go" onClick={onClose}>Done</button>
        : <button type="button" className={`sheet-go${isZeroAddress ? ' danger' : ''}`} onClick={handleConfirm} disabled={busy || !normalizedTarget}>
            {isPending ? 'Confirm in your wallet' : isZeroAddress ? 'Burn instead' : feeWarning ? 'Send anyway' : 'Send'}
          </button>}

      {!busy && !isSuccess && onBurnRequest && <button type="button" className="sheet-alt" onClick={() => { onClose(); onBurnRequest() }}>Burn it instead</button>}
    </Sheet>
  )
}
