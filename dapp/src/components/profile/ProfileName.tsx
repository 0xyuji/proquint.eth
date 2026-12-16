import { useAccount, useReadContract, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { useParams, useNavigate } from 'react-router-dom'
import { useState } from 'react'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { proquintToBytes4 } from '../../libs/proquint'
import { ProfileSearchBar } from './ProfileSearchBar'
import { ProfileHero } from './ProfileHero'
import { ReserveActionsSection } from './ReserveActionsSection'
import { OwnedNamesSection } from './OwnedNamesSection'
import { ProfileActivity } from './ProfileActivity'
import { ResolverSection } from './ResolverSection'
import { ExtendModal } from '../modal/ExtendModal'
import { ActionButtons } from '../utils/ActionButtons'
import { LoadingState } from '../utils/LoadingState'
import { formatTimeRemaining } from '../utils/time'
import { monoStyle } from '../utils/styles'
import { useOwnedNames } from '../../hooks/useOwnedNames'
import { useCurrentTime } from '../../hooks/useCurrentTime'
import { useEvents } from '../../hooks/useEvents'

/**
 * Profile page for a single proquint name (/:cvcvc-cvcvc).
 * Shows ownership, lifecycle status, and owner actions:
 *   primary  — the owner's primary (transfer-locked; Extend/Transfer blocked, Clear Primary available)
 *   reserve  — owned but not primary (Set Primary / Transfer / Burn)
 *   grace    — expired, within 300d grace (owner can renew)
 *   premium  — expired, within 65d premium (anyone can re-register at premium)
 *   free     — fully expired (anyone can register)
 */
export function ProfileName() {
  const { param: urlParam } = useParams<{ param: string }>()
  const { address: connectedAddress } = useAccount()
  const navigate = useNavigate()

  const proquintBytes4 = urlParam ? proquintToBytes4(urlParam.toLowerCase()) as `0x${string}` : undefined
  const tokenId = proquintBytes4 ? BigInt(parseInt(proquintBytes4.slice(2), 16)) : undefined

  // `ownerOf` reverts for burned/never-minted slots, so disable retries and treat an
  // error as "no historical holder" instead of leaving the page on its loading state forever.
  const { data: proquintOwner, isLoading: isLoadingOwner, isError: ownerReadFailed } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'ownerOf',
    args: tokenId !== undefined ? [tokenId] : undefined,
    query: { enabled: tokenId !== undefined, retry: false },
  })

  const { data: expiryTimestamp } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: proquintBytes4 ? [proquintBytes4] : undefined,
    query: { enabled: !!proquintBytes4 },
  })
  const { data: phase } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'phase',
    args: proquintBytes4 ? [proquintBytes4] : undefined,
    query: { enabled: !!proquintBytes4, refetchInterval: 6_000 },
  })

  const { data: ownerPrimaryTokenId } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: proquintOwner ? [proquintOwner] : undefined,
    query: { enabled: !!proquintOwner },
  })

  const proquintName = urlParam || ''
  const isOwner = !!(proquintOwner && connectedAddress && proquintOwner.toLowerCase() === connectedAddress.toLowerCase())
  const ownerPrimaryId = ownerPrimaryTokenId as `0x${string}` | undefined
  const isPrimary = !!(proquintBytes4 && ownerPrimaryId && ownerPrimaryId.toLowerCase() === proquintBytes4.toLowerCase())
  const hasPrimary = !!ownerPrimaryId && ownerPrimaryId !== '0x00000000'

  const isBurned = phase !== undefined && Number(phase) === 5
  const isReserved = phase !== undefined && Number(phase) === 4
  // A burned record is unowned for 15 days, then priced through the standard premium window.
  const premiumOpensAt = expiryTimestamp ? Number(expiryTimestamp) + CONSTANTS.GRACE_PERIOD : 0

  const [showExtendModal, setShowExtendModal] = useState(false)
  const { writeContract, data: clearHash, isPending: isClearing } = useWriteContract()
  const { isSuccess: clearSuccess } = useWaitForTransactionReceipt({ hash: clearHash })

  const handleClearPrimary = () => {
    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: PROQUINT_ABI,
      functionName: 'clearPrimary',
    })
  }
  const { items: ownerItems, loading: ownerItemsLoading } = useOwnedNames(proquintOwner as `0x${string}` | undefined)
  const { events, loading: eventsLoading, lastBlock } = useEvents()

  const now = Math.floor(useCurrentTime() / 1000)
  const expiry = expiryTimestamp ? Number(expiryTimestamp) : 0
  const isActive = phase !== undefined ? Number(phase) === 1 : expiry > now
  const inGrace = phase !== undefined ? Number(phase) === 2
    : !isActive && expiry > 0 && now <= expiry + CONSTANTS.GRACE_PERIOD
  const inPremium = phase !== undefined ? Number(phase) === 3
    : !isActive && expiry > 0 && now > expiry + CONSTANTS.GRACE_PERIOD && now < expiry + CONSTANTS.GRACE_PLUS_PREMIUM
  const isFree = phase !== undefined ? Number(phase) === 0 : !isActive && !inGrace && !inPremium

  const statusLabel = isPrimary && isActive ? 'Primary'
    : isActive ? 'Reserve'
    : inGrace ? 'Grace Period'
    : inPremium ? 'Premium'
    : isBurned ? 'Burned — waiting'
    : isReserved ? 'Reserved'
    : isFree ? 'Available'
    : 'Expired'
  const statusColor = isPrimary && isActive ? 'var(--success)'
    : isActive ? 'var(--primary)'
    : inGrace ? 'var(--warning)'
    : inPremium ? 'var(--warning)'
    : 'var(--text-dim)'

  if (isLoadingOwner && !ownerReadFailed) {
    return (
      <div className="container">
        <div className="card">
          <LoadingState message="Loading profile…" />
        </div>
      </div>
    )
  }

  if (!proquintOwner) {
    const burned = isBurned
    return (
      <div className="container">
        <div className="card">
          <ProfileSearchBar />
          <div style={{ textAlign: 'center', padding: '3rem 1rem' }}>
            <div style={{ fontSize: '1.1rem', fontWeight: 600, marginBottom: '0.75rem' }}>
              {burned ? 'Reserve burned' : isReserved ? 'Reserved twin ID' : 'Name not registered'}
            </div>
            <div style={{ color: 'var(--text-dim)', marginBottom: '1.5rem', lineHeight: 1.6 }}>
              <strong>{proquintName.toUpperCase()}</strong>{' '}
              {burned
                ? 'has no live owner. Premium registration opens when the burn wait ends.'
                : isReserved
                  ? 'is a symmetric twin ID (P1 == P2) and is not registerable.'
                  : 'is available for registration.'}
            </div>
            {burned ? (
              <>
                <div style={{ ...monoStyle, fontSize: '1rem', marginBottom: '1.25rem' }}>
                  Premium opens in {formatTimeRemaining(premiumOpensAt).main}
                </div>
                <button
                  onClick={() => navigate('/register')}
                  disabled
                  style={{ minWidth: '180px' }}
                >
                  Register during premium window
                </button>
              </>
            ) : isReserved ? null : (
              <button onClick={() => navigate('/register')} style={{ minWidth: '180px' }}>
                Register
              </button>
            )}
          </div>
        </div>
      </div>
    )
  }

  return (
    <div className="container">
      <div className="card">
        <ProfileSearchBar />

        <ProfileHero
          title={proquintName}
          subtitle={proquintBytes4}
          ownerAddress={proquintOwner}
          identiconAddress={proquintOwner}
          identiconId={proquintBytes4}
          identiconSize={200}
        />
        {!isActive && (
          <p style={{ textAlign: 'center', color: 'var(--text-dim)' }}>
            The address above is the historical ERC-721 record holder, not the current live name owner.
          </p>
        )}

        {/* Info grid */}
        <div className="info-grid">
          <div className="info-item">
            <div className="info-label">Status</div>
            <div className="info-value" style={{ color: statusColor }}>
              {statusLabel}
            </div>
          </div>
          <div className="info-item">
            <div className="info-label">Expires</div>
            <div className="info-value">{formatTimeRemaining(expiryTimestamp).main}</div>
            <div className="info-sub" style={{ fontSize: '0.7rem', color: 'var(--text-dim)', marginTop: '0.15rem' }}>
              {formatTimeRemaining(expiryTimestamp).sub}
            </div>
          </div>
          <div className="info-item">
            <div className="info-label">Grace Period</div>
            <div className="info-value">
              {expiryTimestamp ? formatTimeRemaining(Number(expiryTimestamp) + CONSTANTS.GRACE_PERIOD).main : '—'}
            </div>
            <div className="info-sub" style={{ fontSize: '0.7rem', color: 'var(--text-dim)', marginTop: '0.15rem' }}>
              {expiryTimestamp ? formatTimeRemaining(Number(expiryTimestamp) + CONSTANTS.GRACE_PERIOD).sub : ''}
            </div>
          </div>
        </div>

        {isActive && proquintBytes4 && (
          <ResolverSection nameId={proquintBytes4} isOwner={isOwner} />
        )}

        {/* Reserve actions for the owner */}
        {!isPrimary && isActive && isOwner && proquintBytes4 && (
          <ReserveActionsSection
            nameId={proquintBytes4}
            isOwner={isOwner}
            ownerHasPrimary={hasPrimary}
            expiryTimestamp={expiryTimestamp}
          />
        )}

        {isPrimary && isOwner && (
          <div style={{
            textAlign: 'center', padding: '1.25rem',
            color: 'var(--text-dim)', fontSize: '0.95rem',
            backgroundColor: 'var(--bg)', border: '1px solid var(--border)', borderRadius: '6px',
            marginTop: '1.5rem'
          }}>
            Your primary name — transfer-locked until cleared.
          </div>
        )}

        {/* Grace-period owned reserve: renew only (transfers/setPrimary/burn need an active name) */}
        {isOwner && !isPrimary && inGrace && proquintBytes4 && (
          <ActionButtons
            style={{ marginTop: '1.5rem' }}
            actions={[
              { label: 'Extend', onClick: () => setShowExtendModal(true) },
            ]}
          />
        )}

        {isPrimary && !isOwner && (
          <div style={{
            textAlign: 'center', padding: '1.25rem',
            color: 'var(--text-dim)', fontSize: '0.95rem',
            backgroundColor: 'var(--bg)', border: '1px solid var(--border)', borderRadius: '6px',
            marginTop: '1.5rem'
          }}>
            The owner's primary name.
          </div>
        )}

        {/* Grace notice */}
        {inGrace && (
          <div style={{
            textAlign: 'center', padding: '1.25rem',
            color: 'var(--text-dim)', fontSize: '0.95rem',
            backgroundColor: 'color-mix(in srgb, var(--warning) 8%, transparent)',
            border: '1px solid color-mix(in srgb, var(--warning) 30%, transparent)', borderRadius: '6px',
            marginTop: '1.5rem'
          }}>
            {isOwner
              ? 'Expired — within the 300-day grace period. Renew to keep it.'
              : 'Expired — within the 300-day grace period. Anyone can pay to renew it.'}
          </div>
        )}

        {/* Premium notice */}
        {inPremium && (
          <div style={{
            textAlign: 'center', padding: '1.25rem',
            color: 'var(--text-dim)', fontSize: '0.95rem',
            backgroundColor: 'color-mix(in srgb, var(--warning) 8%, transparent)',
            border: '1px solid color-mix(in srgb, var(--warning) 30%, transparent)', borderRadius: '6px',
            marginTop: '1.5rem'
          }}>
            In the 65-day premium window — anyone can re-register it at a decaying premium.
          </div>
        )}

        {/* Owner Actions — primary is transfer-locked; reserves handled above */}
        {isOwner && isPrimary && (
          <>
            <ActionButtons
              style={{ marginTop: '1.5rem' }}
              actions={[
                ...(isActive || inGrace ? [{ label: 'Extend', onClick: () => setShowExtendModal(true) }] : []),
                { label: isClearing ? 'Clearing…' : 'Clear Primary', onClick: handleClearPrimary, variant: 'secondary' },
              ]}
            />
            {clearSuccess && (
              <div style={{
                marginTop: '0.75rem', padding: '0.6rem',
                backgroundColor: 'color-mix(in srgb, var(--success) 10%, transparent)',
                border: '1px solid color-mix(in srgb, var(--success) 30%, transparent)',
                borderRadius: '6px', color: 'var(--success)', textAlign: 'center', fontSize: '0.85rem',
              }}>
                ✓ Primary cleared — the name is now a reserve
              </div>
            )}
          </>
        )}

        {/* Non-owner can gift extend (active or grace-period names are renewable by anyone) */}
        {!isOwner && (isActive || inGrace) && proquintOwner && (
          <ActionButtons
            style={{ marginTop: '1.5rem' }}
            actions={[
              { label: 'Extend', onClick: () => setShowExtendModal(true) }
            ]}
          />
        )}

        {/* Register CTA once the name is re-registerable (premium or free) */}
        {!isActive && !inGrace && (
          <div className="actions" style={{ marginTop: '1.5rem', justifyContent: 'center' }}>
            <button onClick={() => navigate('/register')} style={{ minWidth: '180px' }}>
              {inPremium ? 'Register at Premium' : 'Register'}
            </button>
          </div>
        )}
      </div>

      {isActive && (
        <OwnedNamesSection
          items={ownerItems.filter((i) => i.id !== proquintBytes4)}
          loading={ownerItemsLoading}
          onItemClick={(proquint) => navigate(`/${proquint.toLowerCase()}`)}
        />
      )}

      {isActive && (
        <ProfileActivity
          events={events}
          loading={eventsLoading}
          lastBlock={lastBlock}
          scope={connectedAddress
            ? 'Your transactions involving this name.'
            : 'Connect a wallet to see your activity with this name; public history is not indexed here.'}
        />
      )}

      {proquintBytes4 && (
        <ExtendModal
          open={showExtendModal}
          onClose={() => setShowExtendModal(false)}
          nameId={proquintBytes4}
          currentExpiry={expiryTimestamp}
        />
      )}

    </div>
  )
}
