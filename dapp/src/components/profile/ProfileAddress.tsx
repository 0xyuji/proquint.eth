import { useState, useEffect, useMemo } from 'react'
import { useReadContract } from 'wagmi'
import { useParams, useNavigate } from 'react-router-dom'
import { createPublicClient, http } from 'viem'
import { normalize } from 'viem/ens'
import { mainnet } from 'wagmi/chains'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { ProfileSearchBar } from './ProfileSearchBar'
import { ProfileHero } from './ProfileHero'
import { OwnedNamesSection } from './OwnedNamesSection'
import { ProfileActivity } from './ProfileActivity'
import { useOwnedNames } from '../../hooks/useOwnedNames'
import { useEvents } from '../../hooks/EventIndexerContext'
import { ExtendModal } from '../modal/ExtendModal'
import { ActionButtons } from '../utils/ActionButtons'
import { LoadingState } from '../utils/LoadingState'
import { bytes4ToProquint } from '../../libs/proquint'
import { formatTimeRemaining } from '../utils/time'

const ZERO_ID = '0x00000000'

export function ProfileAddress() {
  const { param: urlParam } = useParams<{ param: string }>()
  const navigate = useNavigate()
  const [resolvedAddress, setResolvedAddress] = useState<`0x${string}` | null>(null)
  const [isResolving, setIsResolving] = useState(false)
  const [showExtendModal, setShowExtendModal] = useState(false)
  const { events, loading: eventsLoading, lastBlock } = useEvents()

  const mainnetClient = useMemo(() => createPublicClient({
    chain: mainnet,
    transport: http(),
  }), [])

  const isAddressFormat = urlParam && urlParam.startsWith('0x') && urlParam.length === 42
  const isEnsFormat = urlParam && urlParam.endsWith('.eth')

  useEffect(() => {
    let cancelled = false
    const resolve = async () => {
      if (!urlParam) return

      if (isAddressFormat) {
        setResolvedAddress(urlParam as `0x${string}`)
        setIsResolving(false)
        return
      }

      if (isEnsFormat) {
        try {
          setIsResolving(true)
          const ensAddress = await mainnetClient.getEnsAddress({ name: normalize(urlParam) })
          if (!cancelled && ensAddress) {
            setResolvedAddress(ensAddress as `0x${string}`)
          }
        } catch (err) {
          console.error('ENS resolve error:', err)
        } finally {
          if (!cancelled) setIsResolving(false)
        }
      }
    }
    resolve()
    return () => { cancelled = true }
  }, [urlParam, isAddressFormat, isEnsFormat, mainnetClient])

  const targetAddress = resolvedAddress

  // Primary tokenId (0 if none) — bytes4 id = uint32(tokenId)
  const { data: primaryTokenId } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: targetAddress ? [targetAddress] : undefined,
    query: { enabled: !!targetAddress },
  })

  const tokenId = primaryTokenId ? BigInt(primaryTokenId as bigint) : 0n
  const hasPrimary = tokenId !== 0n
  const primaryId = hasPrimary
    ? (`0x${tokenId.toString(16).padStart(8, '0')}` as `0x${string}`)
    : (ZERO_ID as `0x${string}`)
  const primaryProquint = hasPrimary ? bytes4ToProquint(primaryId).toUpperCase() : null
  const { items: ownedItems, loading: namesLoading } = useOwnedNames(targetAddress || undefined)

  // Get primary name expiry
  const { data: primaryExpiry } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: hasPrimary ? [primaryId] : undefined,
    query: { enabled: hasPrimary },
  })

  if (isResolving) {
    return (
      <div className="container">
        <div className="card">
          <LoadingState message="Loading profile…" />
        </div>
      </div>
    )
  }

  if (!targetAddress) {
    return (
      <div className="container">
        <div className="card">
          <div style={{ textAlign: 'center', padding: '3rem 1rem' }}>
            <div style={{ fontSize: '1.1rem', fontWeight: 600, marginBottom: '0.75rem' }}>
              Address not found
            </div>
            <div style={{ color: 'var(--text-dim)', marginBottom: '1.5rem' }}>
              Could not resolve the address or ENS name.
            </div>
            <button
              onClick={() => navigate('/register')}
              style={{ minWidth: '180px' }}
            >
              Register a name
            </button>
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
          title={primaryProquint || 'NO-PRIMARY'}
          subtitle={hasPrimary ? primaryId.toLowerCase() : undefined}
          onTitleClick={primaryProquint ? () => navigate(`/${primaryProquint.toLowerCase()}`) : undefined}
          ownerAddress={targetAddress}
          identiconAddress={targetAddress}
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

        {/* Renew — anyone can extend any name (gift for non-owners, renewal for the owner) */}
        {hasPrimary && (
          <ActionButtons actions={[
            { label: 'Extend', onClick: () => setShowExtendModal(true) },
          ]} />
        )}
      </div>

      <OwnedNamesSection
        items={ownedItems}
        loading={namesLoading}
        onItemClick={(proquint) => navigate(`/${proquint.toLowerCase()}`)}
      />

      {!hasPrimary && ownedItems.length === 0 && !namesLoading && (
        <div className="card">
          <div style={{
            textAlign: 'center',
            padding: '2rem',
            color: 'var(--text-dim)',
            backgroundColor: 'var(--bg-secondary)',
            borderRadius: '6px',
          }}>
            No proquint names registered
          </div>
        </div>
      )}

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
