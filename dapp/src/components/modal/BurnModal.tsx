import { useState } from 'react'
import { useAccount, useReadContract } from 'wagmi'
import { useTx } from '../../hooks/useTx'
import { formatEther } from 'viem'
import { Sheet } from './Sheet'
import { NameMark } from '../name/parts'
import { TxRef } from '../utils/TxRef'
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
  const { writeContract, hash, state: tx, busy } = useTx() // idle, wallet, confirming, success or failed
  const isPending = tx.kind === 'wallet'
  const isSuccess = tx.kind === 'success'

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

  return (
    <Sheet kicker="Burn" label={`Burn ${proquintName.toLowerCase()}`} title={<NameMark name={proquintName.toLowerCase()} size="md" />} onClose={onClose} locked={tx.kind === 'wallet'} state={tx.kind}>
      <p className="sheet-lead">Give it up for a refund of the days it has left.</p>

      <dl className="bill">
        <div className="bill-total"><dt>Refund</dt><dd>{refund !== undefined ? `${formatEther(refund)} ETH` : '…'}</dd></div>
      </dl>

      <ul className="sheet-list">
        <li>The refund is its unused days at the base price, at least 30 days' worth, paid from what the contract holds, so it can come to less.</li>
        <li>You lose it for good, including its grace and the right to renew it.</li>
        <li>After 15 days it opens to anyone at a premium for 65 days, then it is free.</li>
        <li>Only a reserve can be burned. Clear a primary first.</li>
      </ul>

      {(error || tx.kind === 'failed') && <div className="sheet-msg bad" role="alert">{error || (tx.kind === 'failed' ? tx.message : '')}</div>}
      {tx.kind === 'confirming' && <div className="sheet-msg"><span className="spinner" aria-hidden="true" />Burning…<TxRef hash={hash} /></div>}
      {isSuccess && <div className="sheet-msg ok">Burned. Any refund was sent to your wallet.<TxRef hash={hash} /></div>}

      {isSuccess
        ? <button type="button" className="sheet-go" onClick={onClose}>Done</button>
        : (
          <div className="sheet-row">
            <button type="button" className="secondary" onClick={onClose} disabled={busy}>Keep it</button>
            <button type="button" className="sheet-go danger" onClick={handleConfirm} disabled={busy}>{isPending ? 'Confirm in your wallet' : 'Burn it'}</button>
          </div>
        )}
    </Sheet>
  )
}
