import { keccak256, encodePacked } from 'viem'

export interface CommitmentData {
  data: `0x${string}`
  commitment: `0x${string}`
  timestamp: number
  /** Registration recipient — reserve/premium commitments are bound to this address. */
  receiver?: `0x${string}`
  /** Mint as reserve (registerReserve) rather than the caller's primary (register). */
  isReserve?: boolean
  /** Premium-window re-registration (registerPremium). */
  isPremium?: boolean
  /** Sender/deployment context for in-memory reveal safety. */
  wallet?: `0x${string}`
  chainId?: number
  contract?: `0x${string}`
}

/** A confirmed reveal intent is private to one wallet, deployment, and chain. */
export interface PendingReveal {
  data: CommitmentData
  transactionHash: `0x${string}`
}

function pendingKey(chainId: number, contract: string, wallet: string): string {
  return `pq_pending_reveal_${chainId}_${contract.toLowerCase()}_${wallet.toLowerCase()}`
}

export function savePendingReveal(chainId: number, contract: string, wallet: string, pending: PendingReveal): void {
  try {
    localStorage.setItem(pendingKey(chainId, contract, wallet), JSON.stringify(pending))
  } catch {
    // Storage may be disabled; the in-memory flow remains usable until navigation.
  }
}

export function loadPendingReveal(chainId: number, contract: string, wallet: string): PendingReveal | null {
  try {
    const raw = localStorage.getItem(pendingKey(chainId, contract, wallet))
    if (!raw) return null
    const pending = JSON.parse(raw) as PendingReveal
    if (!/^0x[0-9a-fA-F]{64}$/.test(pending?.data?.commitment)
      || !/^0x[0-9a-fA-F]{64}$/.test(pending?.data?.data)
      || !/^0x[0-9a-fA-F]{64}$/.test(pending?.transactionHash)) return null
    return pending
  } catch {
    return null
  }
}

export function clearPendingReveal(chainId: number, contract: string, wallet: string): void {
  try {
    localStorage.removeItem(pendingKey(chainId, contract, wallet))
  } catch {
    // Storage may be disabled.
  }
}

/**
 * Pack registration input: bytes1(yrs) ++ bytes4(id) ++ bytes27(secret) = bytes32
 * Matches `Registrar._decodeInput` in the deployed `Proquint` core.
 */
export function packRegistrationData(
  years: number,
  proquintId: `0x${string}`,
  secret: `0x${string}`
): `0x${string}` {
  return encodePacked(
    ['uint8', 'bytes4', 'bytes27'],
    [years, proquintId, secret]
  )
}

/**
 * Create commitment matching Registrar.makeCommitment(id, secret, recipient):
 *   commitment = keccak256(abi.encodePacked(ID, secret, recipient, address(this), block.chainid))
 * where ID is the normalized bytes4 and secret is bytes27. The contract address and chain id
 * bind the commitment to this deployment so it can't be replayed elsewhere.
 */
export function createCommitment(
  years: number,
  proquintId: `0x${string}`,
  secret: `0x${string}`,
  recipientAddress: `0x${string}`,
  contractAddress: `0x${string}`,
  chainId: number
): CommitmentData {
  // Pack: uint8 years + bytes4 id + bytes27 secret = bytes32
  const data = packRegistrationData(years, proquintId, secret)

  const commitment = keccak256(
    encodePacked(
      ['bytes4', 'bytes27', 'address', 'address', 'uint256'],
      [proquintId, secret, recipientAddress, contractAddress, BigInt(chainId)]
    )
  )

  return {
    data,
    commitment,
    timestamp: Date.now(),
  }
}

export function checkCommitmentAge(timestamp: number): { ready: boolean; expired: boolean; waitTime?: number } {
  const elapsed = Date.now() - timestamp
  const MIN_WAIT = 25_000  // 25 seconds — MIN_COMMITMENT_AGE
  const MAX_WAIT = 25 * 60 * 1000 // 25 minutes — MAX_COMMITMENT_AGE

  if (elapsed < MIN_WAIT) {
    return { ready: false, expired: false, waitTime: MIN_WAIT - elapsed }
  }

  if (elapsed > MAX_WAIT) {
    return { ready: false, expired: true }
  }

  return { ready: true, expired: false }
}
