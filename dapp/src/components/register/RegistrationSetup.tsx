import { ProquintInput } from '../utils/ProquintInput'
import { ToggleButtons } from '../utils/ToggleButtons'
import { Identicon } from '../utils/Identicon'
import { AddressInput } from '../utils/AddressInput'
import { monoStyle } from '../utils/styles'
import { HelpDot } from '../utils/Tooltip'
import { formatPrice, isTwin, proquintToBytes4 } from '../../libs/proquint'
import { useState, useEffect, useCallback } from 'react'
import { CONSTANTS } from '../../libs/contracts'
import { explorerAddressUrl } from '../../libs/config'

interface RegistrationSetupProps {
  proquint: string
  setProquint: (value: string) => void
  years: number
  setYears: (value: number) => void
  receiver: string
  setReceiver: (value: string) => void
  onResolvedReceiverChange?: (resolved: string | null) => void
  address?: string
  price: bigint
  normalizedProquint: string | null
  normalizedId: string | null
  isAvailable: boolean
  canCommit: boolean
  isPending: boolean
  isConfirming: boolean
  onCommit: () => void
  hasPrimary?: boolean
  isPremium?: boolean
  premiumBlocked?: boolean
  consentBlocked?: boolean
}

export function RegistrationSetup({
  proquint,
  setProquint,
  years,
  setYears,
  receiver,
  setReceiver,
  onResolvedReceiverChange,
  address,
  price,
  normalizedProquint,
  normalizedId,
  isAvailable,
  canCommit,
  isPending,
  isConfirming,
  onCommit,
  hasPrimary = false,
  isPremium = false,
  premiumBlocked = false,
  consentBlocked = false,
}: RegistrationSetupProps) {
  const identiconSize = 200
  const [mintToSelf, setMintToSelf] = useState(true)
  const [resolvedReceiver, setResolvedReceiver] = useState<string | null>(null)
  const handleResolvedReceiver = useCallback((value: string | null) => {
    setResolvedReceiver(value)
    onResolvedReceiverChange?.(value)
  }, [onResolvedReceiverChange])

  // Auto-clear receiver + any resolved address when switching to self
  useEffect(() => {
    if (!mintToSelf) return
    if (receiver) setReceiver('')
    setResolvedReceiver(null)
    onResolvedReceiverChange?.(null)
  }, [mintToSelf, receiver, setReceiver, onResolvedReceiverChange])

  // Twin check
  let isPalin = false
  try {
    if (proquint && normalizedId) isPalin = isTwin(proquintToBytes4(proquint))
  } catch { isPalin = false }

  const isToSelf = mintToSelf || (!resolvedReceiver && !receiver.trim())
  // Reserve note: minting to self while already holding a primary → lands as reserve
  const showReserveNote = hasPrimary && isToSelf && !isPremium
  // Premium note: recipient must not already have a primary (registerPrimary reverts)
  const showPremiumNote = isPremium

  return (
    <div className="card">
      <div className="registration-layout">
        {/* Identicon */}
        {address && (
          <div className="registration-identicon">
            <div style={{ position: 'relative', width: '100%', maxWidth: '200px' }}>
              <Identicon
                address={!mintToSelf && resolvedReceiver ? resolvedReceiver : address}
                size={identiconSize}
                overlayLabel={proquint || undefined}
              />
            </div>
          </div>
        )}

        {/* Inputs */}
        <div className="registration-inputs">
          <div className="form-group" style={{ marginBottom: '1rem' }}>
            <label style={{ fontSize: '1rem', fontWeight: 600, marginBottom: '0.5rem', display: 'block' }}>
              Name
            </label>
            <ProquintInput value={proquint} onChange={setProquint} showBytes4={false} />
          </div>

          {/* Hex ID and Year slider on same line - mobile first */}
          <div style={{
            display: 'grid',
            gridTemplateColumns: '1fr',
            gap: '1rem',
            marginBottom: '1rem'
          }} className="year-hex-grid">
            <div className="form-group" style={{ marginBottom: 0 }}>
              <label htmlFor="hex-id-display" style={{ fontSize: '0.85rem', fontWeight: 500, color: 'var(--text-dim)', marginBottom: '0.25rem', display: 'block' }}>
                Hex ID:
              </label>
              <input
                id="hex-id-display"
                type="text"
                value={normalizedId ?? ''}
                readOnly
                placeholder="0x00000000"
                style={{
                  fontFamily: "'SF Mono', 'Monaco', monospace",
                  fontSize: '0.9rem',
                  padding: '0.6rem 0.75rem',
                  color: 'var(--text-dim)',
                  backgroundColor: 'var(--bg)',
                  cursor: 'default'
                }}
              />
            </div>
            <div className="form-group" style={{ marginBottom: 0 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'baseline', marginBottom: '0.5rem' }}>
                <label style={{ fontSize: '1rem', fontWeight: 600 }}>
                  Duration{isPalin && <span style={{ color: 'var(--warning)', fontSize: '0.85rem', marginLeft: '0.35rem' }}>(Twin 5×)</span>}
                </label>
                <span style={{ fontSize: '1.3rem', fontWeight: 700, color: 'var(--accent)' }}>
                  {years} {years === 1 ? 'yr' : 'yrs'}
                </span>
              </div>
              <input
                id="years-input"
                type="range"
                min={1}
                max={CONSTANTS.MAX_YEARS}
                value={years > CONSTANTS.MAX_YEARS ? CONSTANTS.MAX_YEARS : years}
                onChange={(e) => setYears(Number(e.target.value))}
                style={{ width: '100%', height: '8px', cursor: 'pointer' }}
                title={years > 1 ? 'Exponential: renewing yearly is cheaper' : ''}
              />
            </div>
          </div>
        </div>
      </div>

      {/* Mint To */}
      <div className="form-group" style={{ marginTop: '1.5rem', marginBottom: '1rem' }}>
        <label style={{ fontSize: '1rem', fontWeight: 600, marginBottom: '0.5rem', display: 'block', textAlign: 'center' }}>
          Mint To
        </label>
        <div style={{ marginBottom: '0.75rem' }}>
          <ToggleButtons
            options={[
              { value: 'self', label: 'Self' },
              { value: 'other', label: 'Other' },
            ]}
            value={mintToSelf ? 'self' : 'other'}
            onChange={(v) => setMintToSelf(v === 'self')}
          />
        </div>

        {mintToSelf ? (
          <div style={{
            padding: '0.65rem 0.75rem',
            backgroundColor: 'var(--bg)', border: '1px solid var(--border)', borderRadius: '6px',
            ...monoStyle, fontSize: '0.85rem', color: 'var(--text-dim)'
          }}>
            {address || 'Connect wallet'}
          </div>
        ) : (
          <AddressInput
            value={receiver}
            onChange={setReceiver}
            placeholder="0x… / name.eth / cvcvc-cvcvc"
            currentAddress={address}
            showHelperText={false}
            onResolvedChange={handleResolvedReceiver}
            showResolvedSummary={false}
          />
        )}
      </div>

      {/* Receiver Display */}
      {!mintToSelf && resolvedReceiver && (
        <div style={{
          padding: '1rem',
          marginTop: '1.5rem',
          marginBottom: '1rem',
          backgroundColor: 'color-mix(in srgb, var(--primary) 10%, transparent)',
          border: '1px solid color-mix(in srgb, var(--primary) 30%, transparent)',
          borderRadius: '6px',
        }}>
          <div style={{ fontSize: '0.9rem', color: 'var(--text-dim)', marginBottom: '0.5rem', textAlign: 'center' }}>
            Registering to:
          </div>
          <div style={{ ...monoStyle, fontSize: '0.85rem', color: 'var(--text)', textAlign: 'center', wordBreak: 'break-all' }}>
            {resolvedReceiver}
          </div>
        </div>
      )}

      {/* Info grid */}
      {price > 0n && (
        <div className="info-grid" style={{ marginTop: '1.5rem' }}>
          <div className="info-item">
            <div className="info-label">Cost</div>
            <div className="info-value">{formatPrice(price)} ETH</div>
          </div>
          <div className="info-item">
            <div className="info-label">Normalized</div>
            <div className="info-value">{normalizedProquint?.toUpperCase() ?? '—'}</div>
          </div>
          <div className="info-item">
            <div className="info-label">bytes4</div>
            <div className="info-value">{normalizedId ?? '—'}</div>
          </div>
          <div className="info-item">
            <div className="info-label">Status</div>
            <div className="info-value">{proquint ? (isPremium ? 'Premium' : isAvailable ? 'Available' : 'Not available') : '—'}</div>
          </div>
          {resolvedReceiver && (
            <div className="info-item" style={{ gridColumn: '1 / -1' }}>
              <div className="info-label">Resolved To</div>
              <div className="info-value" style={{ display: 'flex', alignItems: 'center', gap: '0.5rem', flexWrap: 'wrap' }}>
                <Identicon address={resolvedReceiver} size={20} />
                <span style={{ ...monoStyle, fontSize: '0.8rem', flex: 1, minWidth: '180px' }}>{resolvedReceiver}</span>
                {explorerAddressUrl(resolvedReceiver) && (
                  <a href={explorerAddressUrl(resolvedReceiver)} target="_blank" rel="noopener noreferrer"
                    style={{ color: 'var(--accent)', textDecoration: 'none', fontSize: '0.8rem', fontWeight: 500 }}>
                    Explorer ↗
                  </a>
                )}
              </div>
            </div>
          )}
        </div>
      )}

      {/* Reserve note — self-mint while holding a primary */}
      {showReserveNote && (
        <div style={{
          padding: '1rem', marginBottom: '1rem', marginTop: '1rem',
          backgroundColor: 'color-mix(in srgb, var(--primary) 8%, transparent)',
          border: '1px solid color-mix(in srgb, var(--primary) 30%, transparent)',
          borderRadius: '6px', fontSize: '0.95rem', lineHeight: 1.6
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '0.5rem', marginBottom: '0.3rem' }}>
            <strong style={{ color: 'var(--primary)', fontSize: '1rem' }}>Reserve Name</strong>
            <HelpDot text="You already have a primary. This name mints directly as a reserve — owned, transferable, and promotable to primary at any time." position="bottom" />
          </div>
          <span style={{ color: 'var(--text-dim)' }}>
            You already have a primary name — this one will be owned as a <strong style={{ color: 'var(--text)' }}>reserve</strong>. Promote it later with <code>Set Primary</code>.
          </span>
        </div>
      )}

      {/* Premium note */}
      {showPremiumNote && (
        <div style={{
          padding: '1rem', marginBottom: '1rem', marginTop: '1rem',
          backgroundColor: 'color-mix(in srgb, var(--warning) 10%, transparent)',
          border: '1px solid color-mix(in srgb, var(--warning) 30%, transparent)',
          borderRadius: '6px', fontSize: '0.95rem', lineHeight: 1.6
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '0.5rem', marginBottom: '0.3rem' }}>
            <strong style={{ color: 'var(--warning)', fontSize: '1rem' }}>Premium Period</strong>
            <HelpDot text="This name expired and is in the 65-day premium window. Price includes a decaying surcharge." position="bottom" />
          </div>
          <span style={{ color: 'var(--text-dim)' }}>
            Expired name in the <strong style={{ color: 'var(--text)' }}>65-day premium window</strong> — the price includes a decaying surcharge. The recipient must not already have a primary.
          </span>
          {premiumBlocked && (
            <div style={{ marginTop: '0.6rem', color: 'var(--danger)', fontWeight: 600 }}>
              The selected recipient already has a primary — premium registration would revert. Clear that primary first or choose a different recipient.
            </div>
          )}
        </div>
      )}

      {/* Consent note — minting to someone else (reserve or premium) requires their opt-in */}
      {consentBlocked && (
        <div style={{
          padding: '1rem', marginBottom: '1rem', marginTop: '1rem',
          backgroundColor: 'color-mix(in srgb, var(--danger) 10%, transparent)',
          border: '1px solid color-mix(in srgb, var(--danger) 30%, transparent)',
          borderRadius: '6px', fontSize: '0.95rem', lineHeight: 1.6
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '0.5rem', marginBottom: '0.3rem' }}>
            <strong style={{ color: 'var(--danger)', fontSize: '1rem' }}>Recipient hasn't opted in</strong>
            <HelpDot text="Minting to another address — registerReserve or registerPremium — requires that address to accept reserves first (setAcceptsReserves). This prevents unsolicited mints filling a balance, and unsolicited primary claims." position="bottom" />
          </div>
          <span style={{ color: 'var(--text-dim)' }}>
            This recipient has not opted in to receiving names from others — the mint would revert. Ask them to enable <strong style={{ color: 'var(--text)' }}>Accept reserves</strong>, or mint to yourself.
          </span>
        </div>
      )}

      {/* Commit button */}
      <div className="actions" style={{ marginTop: '2rem' }}>
        <button
          onClick={onCommit}
          disabled={!canCommit || isPending || isConfirming}
          style={{ width: '100%', fontWeight: 600, fontSize: '1.05rem', padding: '0.9rem 1.5rem' }}
        >
          {isPending || isConfirming ? 'Committing…' : premiumBlocked ? 'Recipient has primary' : consentBlocked ? 'Recipient not opted in' : isAvailable ? 'Commit' : 'Unavailable'}
        </button>
        <div style={{ textAlign: 'center', marginTop: '0.5rem', fontSize: '0.75rem', color: 'var(--text-dim)' }}>
          Commit fee: {formatPrice(CONSTANTS.COMMIT_FEE)} ETH (non-refundable)
        </div>
      </div>
    </div>
  )
}
