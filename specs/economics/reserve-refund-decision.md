# Burn / refund policy

- `burn(bytes4 id)` is holder-only, requires non-primary and an active or fully-free name
  (`exp > now || now >= exp + PREMIUM_END`). Grace/premium burns revert `Expired`.
- Payout quote: `max(30, ceil(max(expiry − now, 0) / 1 day)) × PRICE_PER_DAY`, capped by contract
  balance. No escrow; `withdraw()` can underfund later burns; a contract that cannot receive ETH
  reverts a nonzero payout. Zero payout skips the ETH call.
- Burned record stores `owner = 0` with back-dated expiry `burnedAt + BURN_WAIT − GRACE_PERIOD`:
  unavailable for 15 days (`BurnWait`), then 65-day premium window, then free. `refundQuote(id)`
  returns 0 for unowned records.
- Fully-free owned records still count in holder balance until burned or same-ID re-registration.
