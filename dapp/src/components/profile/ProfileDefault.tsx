import { useState } from 'react'
import { useAccount, useReadContract, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { useNavigate } from 'react-router-dom'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { ProfileSearchBar } from './ProfileSearchBar'
import { useEvents } from '../../hooks/useEvents'
import { useOwnedNames } from '../../hooks/useOwnedNames'
import { ExtendModal } from '../modal/ExtendModal'
import { ProfileHero } from './ProfileHero'
import { ReserveAlert } from './ReserveAlert'
import { ProfileActivity } from './ProfileActivity'
import { OwnedNamesSection } from './OwnedNamesSection'
import { ActionButtons } from '../utils/ActionButtons'
import { LoadingState } from '../utils/LoadingState'
import { bytes4ToProquint } from '../../libs/proquint'
import { ResolverSection } from './ResolverSection'
import { formatTimeRemaining } from '../utils/time'

const ZERO_ID = '0x00000000'

export function ProfileDefault() {
  const { address: connectedAddress } = useAccount()
  const { events, loading: eventsLoading, lastBlock } = useEvents()
  const { items: ownedItems, reserveItems, loading: namesLoading } = useOwnedNames(connectedAddress)
  const [showExtendModal, setShowExtendModal] = useState(false)

  const navigate = useNavigate()

  // Primary canonical ID (0x00000000 if none)
  const { data: primaryTokenId } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: connectedAddress ? [connectedAddress] : undefined,
    query: { enabled: !!connectedAddress },
  })

  const hasPrimary = !!primaryTokenId && primaryTokenId !== '0x00000000'
  const primaryId = hasPrimary ? (primaryTokenId as `0x${string}`) : (ZERO_ID as `0x${string}`)
  const primaryProquint = hasPrimary ? bytes4ToProquint(primaryId).toUpperCase() : null

  // Clear primary → demotes to reserve, releases the transfer lock
  const { writeContract, data: clearHash, isPending: isClearing } = useWriteContract()
  const { isSuccess: clearSuccess } = useWaitForTransactionReceipt({ hash: clearHash })

  const handleClearPrimary = () => {
    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: PROQUINT_ABI,
      functionName: 'clearPrimary',
    })
  }

  // Get primary name expiry
  const { data: primaryExpiry } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: hasPrimary ? [primaryId] : undefined,
    query: { enabled: hasPrimary },
  })

  if (!connectedAddress) {
    return (
      <div className="container">
        <div className="card">
          <LoadingState message="Connect your wallet to view your profile" />
        </div>
      </div>
    )
  }

  return (
    <div className="container">
      <div className="card">
        <ProfileSearchBar />

        {reserveItems.length > 0 && <ReserveAlert count={reserveItems.length} />}

        <ProfileHero
          title={primaryProquint || 'NO-PRIMARY'}
          subtitle={hasPrimary ? primaryId.toLowerCase() : undefined}
          onTitleClick={primaryProquint ? () => navigate(`/${primaryProquint.toLowerCase()}`) : undefined}
          ownerAddress={connectedAddress}
          identiconAddress={connectedAddress}
          identiconId={hasPrimary ? primaryId : undefined}
          identiconSize={180}
        />

        <div className="info-grid">
          <div className="info-item">
            <div className="info-label">Primary</div>
            <div className="info-value">{primaryProquint ? primaryProquint.toUpperCase() : 'None'}</div>
          </div>
          <div className="info-item">
            <div className="info-label">Owned</div>
            <div className="info-value">{ownedItems.length}</div>
          </div>
          <div className="info-item">
            <div className="info-label">Reserves</div>
            <div className="info-value">{reserveItems.length}</div>
          </div>
          {hasPrimary && primaryExpiry && (
            <>
              <div className="info-item">
                <div className="info-label">Expires</div>
                <div className="info-value">{formatTimeRemaining(primaryExpiry).main}</div>
                <div className="info-sub" style={{ fontSize: '0.7rem', color: 'var(--text-dim)', marginTop: '0.15rem' }}>
                  {formatTimeRemaining(primaryExpiry).sub}
                </div>
              </div>
              <div className="info-item">
                <div className="info-label">Grace Period</div>
                <div className="info-value">{formatTimeRemaining(Number(primaryExpiry) + CONSTANTS.GRACE_PERIOD).main}</div>
                <div className="info-sub" style={{ fontSize: '0.7rem', color: 'var(--text-dim)', marginTop: '0.15rem' }}>
                  {formatTimeRemaining(Number(primaryExpiry) + CONSTANTS.GRACE_PERIOD).sub}
                </div>
              </div>
            </>
          )}
        </div>

        {hasPrimary && <ResolverSection nameId={primaryId} isOwner />}

        {/* Primary actions — primary is transfer-locked; clear it to transfer/burn */}
        {hasPrimary && (
          <>
            <ActionButtons actions={[
              { label: 'Extend', onClick: () => setShowExtendModal(true) },
              { label: isClearing ? 'Clearing…' : 'Clear Primary', onClick: handleClearPrimary, variant: 'secondary' }
            ]} />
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
      </div>

      <OwnedNamesSection
        items={ownedItems}
        loading={namesLoading}
        onItemClick={(proquint) => navigate(`/${proquint.toLowerCase()}`)}
      />

      {hasPrimary && (
        <ExtendModal
          open={showExtendModal}
          onClose={() => setShowExtendModal(false)}
          nameId={primaryId}
          currentExpiry={primaryExpiry}
        />
      )}

      <ProfileActivity events={events} loading={eventsLoading} lastBlock={lastBlock} />
    </div>
  )
}
