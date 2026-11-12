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
}

/**
 * Pack registration input: bytes1(yrs) ++ bytes4(id) ++ bytes27(secret) = bytes32
 * Matches ProquintNFT.sol input layout.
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

export function saveCommitment(commitment: `0x${string}`, data: CommitmentData): void {
  const commitments = JSON.parse(localStorage.getItem('commitments') || '{}')
  commitments[commitment] = data
  localStorage.setItem('commitments', JSON.stringify(commitments))
}

export function getCommitment(commitment: `0x${string}`): CommitmentData | null {
  const commitments = JSON.parse(localStorage.getItem('commitments') || '{}')
  return commitments[commitment] || null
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
