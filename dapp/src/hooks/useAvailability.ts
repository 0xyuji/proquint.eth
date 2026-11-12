import { useReadContract } from 'wagmi'
import { CONTRACTS, CONSTANTS } from '../libs/contracts'
import { proquintToBytes4 } from '../libs/proquint'
import { PROQUINT_ABI } from '../libs/abi/ERC721ABI'
import type { AvailabilityResult } from '../types'

export function useAvailability(proquintString: string) {
  let proquintId: `0x${string}` = '0x00000000'
  try {
    proquintId = proquintString ? proquintToBytes4(proquintString) : '0x00000000'
  } catch {
    // Invalid proquint format while typing - use default
  }

  const { data: expiry, isLoading } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: [proquintId],
    query: { enabled: !!proquintString },
  })

  const checkAvailability = (): AvailabilityResult => {
    // Distinguish an in-flight/disabled read (`undefined`) from a FREE name (`0n`): treating
    // `undefined` as available would let a commit pick the wrong registration path on a premium name.
    if (expiry === undefined) {
      return { status: 'loading' }
    }
    if (expiry === 0n) {
      return { status: 'available', type: 'new' }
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
  }
}
