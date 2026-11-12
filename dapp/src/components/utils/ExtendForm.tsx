import { useState } from 'react'
import { useAccount, useWriteContract, useWaitForTransactionReceipt, useReadContract } from 'wagmi'
import { ProquintInput } from './ProquintInput'
import { useAvailability } from '../../hooks/useAvailability'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI, REGISTRAR_ABI } from '../../libs/abi/ERC721ABI'
import { proquintToBytes4, bytes4ToProquint, validateProquint, calculateRenewPrice, formatPrice } from '../../libs/proquint'

export function ExtendForm() {
  const { address } = useAccount()
  const [proquint, setProquint] = useState('')
  const [years, setYears] = useState(1)
  const { isLoading } = useAvailability(proquint)

  const normalizedId: `0x${string}` | null = (() => {
    try {
      return validateProquint(proquint) ? proquintToBytes4(proquint) : null
    } catch {
      return null
    }
  })()
  const normalizedProquint = normalizedId ? bytes4ToProquint(normalizedId).toUpperCase() : null

  const { writeContract, data: hash, isPending } = useWriteContract()
  const { isLoading: isConfirming, isSuccess } = useWaitForTransactionReceipt({ hash })

  const { data: expiryTs } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: normalizedId ? [normalizedId] : undefined,
    query: { enabled: !!normalizedId },
  })

  const isPalin = normalizedProquint ? normalizedProquint.split('-')[0] === normalizedProquint.split('-')[1] : false
  const remaining = expiryTs ? Math.max(0, Number(expiryTs) - Math.floor(Date.now() / 1000)) : 0
  const price = proquint && validateProquint(proquint) ? calculateRenewPrice(years, remaining, isPalin) : 0n
  // `renew` reverts unless the name is active or inside grace (expiry view returns 0 once free)
  const expiryNum = expiryTs ? Number(expiryTs) : 0
  const renewable = expiryNum > 0 && Math.floor(Date.now() / 1000) <= expiryNum + CONSTANTS.GRACE_PERIOD
  const canExtend = proquint && validateProquint(proquint) && renewable && years >= 1 && years <= CONSTANTS.MAX_YEARS && !isLoading

  const handleExtend = () => {
    if (!address || !normalizedId) return
    // renew(input: bytes5) — bytes1(yrs) ++ bytes4(id)
    const input = `0x${years.toString(16).padStart(2, '0')}${normalizedId.slice(2)}` as `0x${string}`
    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: REGISTRAR_ABI,
      functionName: 'renew',
      args: [input],
      value: price,
    })
  }

  return (
    <div className="container">
      <h2 className="page-title">Extend</h2>

      <div className="card">
        <div className="form-group">
          <label>Proquint Name</label>
          <ProquintInput value={proquint} onChange={setProquint} showRandom={false} showBytes4={true} />
        </div>

        <div className="form-group">
          <label>Additional Years (1-{CONSTANTS.MAX_YEARS})</label>
          <input
            type="number"
            min={1}
            max={CONSTANTS.MAX_YEARS}
            value={years}
            onChange={(e) => setYears(Number(e.target.value))}
          />
        </div>

        {normalizedId && expiryTs !== undefined && !renewable && (
          <p style={{ marginTop: '0.5rem', color: 'var(--warning)', fontSize: '0.85rem' }}>
            {expiryNum > 0
              ? 'Past the grace window — this name is in premium and can no longer be renewed.'
              : "This name isn't registered or has fully lapsed — it's available for registration, not extension."}
          </p>
        )}

        {price > 0n && (
          <div className="info-grid">
            <div className="info-item">
              <div className="info-label">Cost</div>
              <div className="info-value">{formatPrice(price)} ETH</div>
            </div>
            <div className="info-item">
              <div className="info-label">Normalized</div>
              <div className="info-value">{normalizedProquint ?? '—'}</div>
            </div>
            <div className="info-item">
              <div className="info-label">bytes4</div>
              <div className="info-value">{normalizedId ?? '—'}</div>
            </div>
          </div>
        )}

        <div className="actions">
          <button onClick={handleExtend} disabled={!canExtend || isPending}>
            {isPending ? 'Extending...' : 'Extend'}
          </button>
        </div>

        {isConfirming && <p style={{ marginTop: '1rem', color: 'var(--text-dim)' }}>⏳ Confirming...</p>}
        {isSuccess && <p style={{ marginTop: '1rem', color: 'var(--accent)' }}>✓ Extension complete!</p>}
      </div>
    </div>
  )
}
