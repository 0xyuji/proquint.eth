import { useReadContract } from 'wagmi'
import { CONTRACTS, CONSTANTS } from '../libs/contracts'
import { proquintToBytes4 } from '../libs/proquint'
import { PROQUINT_ABI } from '../libs/abi/ERC721ABI'
import type { AvailabilityResult } from '../types'
import { phaseOf } from '../libs/state/lifecycle'

export function useAvailability(proquintString: string) {
  let proquintId: `0x${string}` = '0x00000000'
  try {
    proquintId = proquintString ? proquintToBytes4(proquintString) : '0x00000000'
  } catch {
    // Invalid proquint format while typing - use default
  }

  const { data: expiry, isLoading, isError: expiryFailed } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: [proquintId],
    query: { enabled: !!proquintString },
  })
  const { data: phase, isError: phaseFailed } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'phase',
    args: [proquintId],
    query: { enabled: !!proquintString },
  })

  const checkAvailability = (): AvailabilityResult => {
    // Distinguish an in-flight/disabled read (`undefined`) from a FREE name (`0n`): treating
    // `undefined` as available would let a commit pick the wrong registration path on a premium name.
    if (expiry === undefined || phase === undefined) {
      return { status: 'loading' }
    }
    const at = phaseOf(phase) // the contract's own word for where the name is: libs/state/lifecycle.ts
    if (at === 'reserved') {
      return { status: 'unavailable', message: 'Reserved twin ID: P1 == P2 names are not registerable' }
    }
    if (at === 'burned') {
      return { status: 'burned', message: 'Burned name: waiting 15 days before premium registration' }
    }
    if (expiry === 0n) {
      return { status: 'available', type: 'new' }
    }
    // A burned record uses a back-dated expiry. Its premium phase is defined by the
    // contract, not by the ordinary owned-name grace calculation below.
    if (at === 'premium') {
      return {
        status: 'premium',
        message: 'Premium period - higher cost',
        expiryDate: new Date(Number(expiry) * 1000),
        expiry: Number(expiry),
      }
    }

    const now = Math.floor(Date.now() / 1000)
    const expiryNum = Number(expiry)

    if (now < expiryNum) {
      return { status: 'taken', expiryDate: new Date(expiryNum * 1000), expiry: expiryNum }
    }

    const elapsed = now - expiryNum

    // Contract: grace runs through `expiry + GRACE_PERIOD` inclusive; premium is the half-open
    // window `(expiry + GRACE_PERIOD, expiry + PREMIUM_END)`.
    if (elapsed <= CONSTANTS.GRACE_PERIOD) {
      return {
        status: 'grace',
        message: 'In grace period - renewable, not re-registerable yet',
        expiryDate: new Date(expiryNum * 1000),
        expiry: expiryNum,
      }
    }

    if (elapsed < CONSTANTS.GRACE_PLUS_PREMIUM) {
      return {
        status: 'premium',
        message: 'Premium period - higher cost',
        expiryDate: new Date(expiryNum * 1000),
        expiry: expiryNum,
      }
    }

    return {
      status: 'available',
      type: 'expired',
      message: 'Available for registration',
    }
  }

  return {
    availability: checkAvailability(),
    isLoading,
    /** a read failed (no connection, no contract there): `loading` will not resolve by waiting */
    failed: (expiryFailed || phaseFailed) && (expiry === undefined || phase === undefined),
  }
}
