import { getContractAddress } from './config'

// Proquint registry contract (the ERC-721 + primary/reserve ownership layer).
// Address is read from user config (localStorage) so it works with local anvil or mainnet.
export const CONTRACTS = {
  get ProquintNFT(): `0x${string}` {
    return getContractAddress()
  },
} as const

// Client-side mirror of the on-chain `Config` constants, for synchronous render/price math.
// Every value here is also readable from the contract (they are all `public constant` — see
// `PROQUINT_ABI`), so if one ever drifts, read the on-chain value to confirm the source of truth.
// All values are in seconds / wei.
export const CONSTANTS = {
  // Registrar pricing
  PRICE_PER_YEAR: 365_000_000_000_000n,       // 0.000365 ETH (1 szabo/day)
  TWIN_MULTIPLIER: 5n,
  COMMIT_FEE: 1_000_000_000_000n,             // 1 szabo, non-refundable
  PREMIUM_START: 65_000_000_000_000_000_000n, // 65 ETH decaying premium
  MIN_COMMITMENT_AGE: 25,                     // 25 seconds
  MAX_COMMITMENT_AGE: 25 * 60,                // 25 minutes

  // Registry lifecycle
  REGISTRATION_PERIOD: 365 * 24 * 60 * 60,   // 1 year
  GRACE_PERIOD: 300 * 24 * 60 * 60,          // 300 days
  PREMIUM_PERIOD: 65 * 24 * 60 * 60,         // 65 days
  GRACE_PLUS_PREMIUM: 365 * 24 * 60 * 60,    // 365 days
  MAX_YEARS: 12,

  // Movement fee (receiver-side, deducted from expiry on every transfer)
  MAX_IDS: 255,                               // hard cap on owned IDs per address
  FEE_FREE_COUNT: 12,                         // flat fee below this count
  DEFAULT_TRANSFER_FEE: 7 * 24 * 60 * 60,     // 7 days
} as const
