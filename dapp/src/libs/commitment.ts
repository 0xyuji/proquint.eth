import { keccak256, encodePacked } from 'viem'

export interface CommitmentData {
  data: `0x${string}`
  commitment: `0x${string}`
  timestamp: number
  /** Registration recipient — reserve/premium commitments are bound to this address. */
  receiver?: `0x${string}`
  /** Mint as reserve (registerTo) rather than the caller's primary (register). */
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
 * Matches the inline packed-input decoding in the `Proquint` registrar.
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

/** Search the 27-byte secret space; yield periodically so the UI stays responsive. */
export async function mineCommitment(
  years: number, id: `0x${string}`, recipient: `0x${string}`,
  contract: `0x${string}`, chainId: number, sender: `0x${string}`, bits: number
): Promise<CommitmentData> {
  if (!Number.isInteger(bits) || bits < 0 || bits > 32) throw new Error('Unsupported commitment difficulty')
  const prefix = BigInt(bits) === 0n ? 0n : ((1n << BigInt(bits)) - 1n) << BigInt(256 - bits)
  const mask = (1n << 216n) - 1n
  const random = crypto.getRandomValues(new Uint8Array(27))
  let candidate = BigInt(`0x${Array.from(random, b => b.toString(16).padStart(2, '0')).join('')}`)
  for (let i = 0; i < 2 ** 32; i++) {
    const secret = `0x${candidate.toString(16).padStart(54, '0')}` as `0x${string}`
    const result = createCommitment(years, id, secret, recipient, contract, chainId)
    const work = keccak256(encodePacked(['bytes32', 'address'], [result.commitment, sender]))
    if ((BigInt(work) & prefix) === 0n) return result
    candidate = (candidate + 1n) & mask
    if (i % 4096 === 4095) await new Promise(resolve => setTimeout(resolve, 0))
  }
  throw new Error('Could not find a valid commitment; please retry')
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
