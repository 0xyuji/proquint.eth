export type AvailabilityStatus = 'loading' | 'available' | 'taken' | 'grace' | 'premium' | 'burned' | 'unavailable'

export interface AvailabilityResult {
  status: AvailabilityStatus
  type?: 'new' | 'expired'
  message?: string
  expiryDate?: Date
  /** Raw expiry deadline in seconds (0 when never registered / fully expired) */
  expiry?: number
}

export interface PremiumPrice {
  rent: bigint
  premium: bigint
  total: bigint
}
