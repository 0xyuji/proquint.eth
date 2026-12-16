import { useState } from 'react'
import { useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { TransferModal } from '../modal/TransferModal'
import { BurnModal } from '../modal/BurnModal'
import { ExtendModal } from '../modal/ExtendModal'
import { bytes4ToProquint } from '../../libs/proquint'
import { monoStyle, compactButtonStyle } from '../utils/styles'
import { useCurrentTime } from '../../hooks/useCurrentTime'

interface ReserveStatusSectionProps {
  nameId: `0x${string}`        // bytes4 ID of this reserve name
  isOwner: boolean            // connected wallet owns this name
  ownerHasPrimary: boolean    // owner already has a primary (setPrimary still works — it swaps)
  expiryTimestamp?: bigint    // registration expiry
}

function formatDate(ts: number): string {
  if (!ts) return '—'
  return new Date(ts * 1000).toLocaleDateString('en-US', {
    month: 'short', day: 'numeric', year: 'numeric',
    hour: '2-digit', minute: '2-digit',
  })
}

/**
 * Actions available on a reserve (owned-but-not-primary) name:
 *   setPrimary   — promote to primary (swap if one exists)
 *   extend       — renew/extend expiry (anyone can renew any name)
 *   transfer     — sends to another address as reserve (time fee applies)
 *   burn — burn for a balance-funded, best-effort base-day refund
 */
export function ReserveActionsSection({
  nameId,
  isOwner,
  ownerHasPrimary,
  expiryTimestamp,
}: ReserveStatusSectionProps) {
  const [isTransferModalOpen, setIsTransferModalOpen] = useState(false)
  const [showBurnModal, setShowBurnModal] = useState(false)
  const [showExtendModal, setShowExtendModal] = useState(false)
  const { writeContract, data: hash, isPending } = useWriteContract()
  const { isSuccess } = useWaitForTransactionReceipt({ hash })

  const proquintName = bytes4ToProquint(nameId).toUpperCase()
  const expiry = expiryTimestamp ? Number(expiryTimestamp) : 0
  // `expiryTimestamp` is the *effective* `expiry(bytes4)` (`0` once fully free), so `expiry > now`
  // is true only for an active name. `burn` requires active or fully-free — and the parent
  // only renders this section for active reserves, so burn is always valid here. (Burning a
  // fully-free owned reserve is not reachable from the UI; see `tasks.md` P3.)
  const now = Math.floor(useCurrentTime() / 1000)
  const burnable = expiry > now

  const handleSetPrimary = () => {
    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: PROQUINT_ABI,
      functionName: 'setPrimary',
      args: [nameId],
    })
  }

  const cardBg: React.CSSProperties = {
    padding: '0.75rem', background: 'var(--bg)',
    border: '1px solid var(--border)', borderRadius: '6px',
    textAlign: 'center',
  }

  return (
    <div style={{ marginTop: '1.25rem' }}>
      {isOwner && (
        <div style={{
          padding: '0.6rem 0.75rem', marginBottom: '0.75rem',
          backgroundColor: 'color-mix(in srgb, var(--primary) 8%, transparent)',
          border: '1px solid color-mix(in srgb, var(--primary) 30%, transparent)',
          borderRadius: '6px', fontSize: '0.85rem', color: 'var(--text)', lineHeight: 1.5,
        }}>
          <strong style={{ color: 'var(--primary)' }}>Reserve Name — </strong>
          <span style={{ color: 'var(--text-dim)' }}>
            {ownerHasPrimary
              ? 'Owned as a reserve. Set as primary to swap, or transfer/burn it.'
              : 'Owned as a reserve. Set it as your primary name.'}
          </span>
        </div>
      )}

      {/* Info cards */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(140px, 1fr))', gap: '0.5rem', marginBottom: '1rem' }}>
        <div style={cardBg}>
          <div style={{ fontSize: '0.7rem', color: 'var(--text-dim)', textTransform: 'uppercase', letterSpacing: '0.05em', marginBottom: '0.35rem' }}>
            Status
          </div>
          <div style={{ ...monoStyle, fontSize: '1rem', fontWeight: 700, color: 'var(--primary)', marginBottom: '0.2rem' }}>
            Reserve
          </div>
          <div style={{ fontSize: '0.7rem', color: 'var(--text-dim)' }}>
            owned, not primary
          </div>
        </div>

        <div style={cardBg}>
          <div style={{ fontSize: '0.7rem', color: 'var(--text-dim)', textTransform: 'uppercase', letterSpacing: '0.05em', marginBottom: '0.35rem' }}>
            Expires
          </div>
          <div style={{ ...monoStyle, fontSize: '1rem', fontWeight: 700, color: 'var(--text)', marginBottom: '0.2rem' }}>
            {expiry ? formatDate(expiry).split(',')[0] : '—'}
          </div>
          <div style={{ fontSize: '0.7rem', color: 'var(--text-dim)' }}>
            {expiry ? formatDate(expiry).split(',').slice(1).join(',').trim() : ''}
          </div>
        </div>
      </div>

      {/* Owner actions */}
      {isOwner && (
        <div style={{ display: 'flex', gap: '0.5rem', flexWrap: 'nowrap', justifyContent: 'center' }}>
          <button
            onClick={handleSetPrimary}
            disabled={isPending}
            style={compactButtonStyle}
            title={ownerHasPrimary ? 'Swap primary to this name' : 'Set as your primary'}
          >
            {isPending ? '…' : 'Set Primary'}
          </button>
          <button
            onClick={() => setShowExtendModal(true)}
            disabled={isPending}
            className="secondary"
            style={compactButtonStyle}
            title="Extend the registration expiry"
          >
            Extend
          </button>
          <button
            onClick={() => setIsTransferModalOpen(true)}
            disabled={isPending}
            className="secondary"
            style={compactButtonStyle}
            title={`Transfer deducts a time fee from expiry (flat 7d under ${CONSTANTS.FEE_FREE_COUNT} IDs)`}
          >
            Transfer
          </button>
          <button
            onClick={() => setShowBurnModal(true)}
            disabled={isPending || !burnable}
            style={{
              ...compactButtonStyle,
              backgroundColor: burnable ? 'var(--danger)' : 'var(--border)',
              color: '#fff',
              cursor: burnable ? 'pointer' : 'not-allowed'
            }}
            title={
              burnable
                ? 'Burn this reserve name — refund depends on contract balance'
                : 'Cannot burn during grace/premium — renew or wait until it is fully free'
            }
          >
            Burn
          </button>
        </div>
      )}

      {isSuccess && (
        <div style={{
          marginTop: '0.75rem', padding: '0.6rem',
          backgroundColor: 'color-mix(in srgb, var(--success) 10%, transparent)',
          border: '1px solid color-mix(in srgb, var(--success) 30%, transparent)',
          borderRadius: '6px', color: 'var(--success)', textAlign: 'center', fontSize: '0.85rem',
        }}>
          ✓ Transaction successful
        </div>
      )}

      <BurnModal
        open={showBurnModal}
        onClose={() => setShowBurnModal(false)}
        nameId={nameId}
        proquintName={proquintName}
      />

      <ExtendModal
        open={showExtendModal}
        onClose={() => setShowExtendModal(false)}
        nameId={nameId}
        currentExpiry={expiryTimestamp}
      />

      <TransferModal
        open={isTransferModalOpen}
        onClose={() => setIsTransferModalOpen(false)}
        nameId={nameId}
        proquintName={proquintName}
        expiryTimestamp={expiryTimestamp}
        onBurnRequest={() => {
          setIsTransferModalOpen(false)
          setShowBurnModal(true)
        }}
      />
    </div>
  )
}
