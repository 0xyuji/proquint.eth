# Paid attendance and renewal pricing — R&D note

**Core premise:** one normalized `bytes4` ID is one NFT with an expiry. **Renewal payment is
attendance**: the owner can pay, or anyone sufficiently motivated to spend ETH on that ID can pay.
It is deliberately not a signature or proof of which human returned. Do not introduce owner-only
renewal, privileged keepers, stake hooks, or bridge permissions to "fix" this.

## Current behavior (checked against `src/Registrar.sol`)

- `renew(bytes5)` is payable and permissionless through the 300-day grace period (inclusive).
  After grace it fails; during grace it extends from the *old* expiry, not from today.
- The base annual price `P = 0.000365 ETH` is real payment. At registration a term of `n` years
  costs `(2^n − 1)P` (twins ×5), making multi-year prepayment exponentially more expensive than
  a one-year start. Maximum prepaid horizon is 12 years.
- Renewal of `n` years with `r` **seconds** remaining charges
  `(2^(floor(r / 365d) + n) − 2^floor(r / 365d))P`. During grace `r = 0`.
  The **cap** checks the raw seconds, `r + n·365d <= 12·365d`, not the floored years.
  This avoids silently letting a partial year extend beyond the maximum horizon.
- `renew` is not subject to `noBatching`. An unprivileged external caller can group renewals by
  paying the quote for each ID; `test_renew_externalBatchNeedsNoSpecialAccess` proves this in a
  test-only helper. Registration-side calls still require separate transactions. No production
  batcher or stake/bridge integration is proposed.

### One-year / two-year boundary (normal IDs; multiply all by 5 for twins)

| Term bought now | Remaining at payment | Renewal price | New expiry |
| --- | --- | --- | --- |
| registration, 1 year | fresh | P | now + 365d |
| registration, 2 years | fresh | 3P | now + 730d |
| renew 1 year | 0 to <365d (incl. grace at 0) | P | old expiry + 365d |
| renew 1 year | exactly 365d | 2P | old expiry + 365d |
| renew 1 year | exactly 730d | 4P | old expiry + 365d |
| renew 2 years | 0 to <365d | 3P | old expiry + 730d |
| renew 2 years | exactly 365d | 6P | old expiry + 730d |

**Boundary is sharp:** renewing with exactly one full year left costs `2P` for another year;
waiting one second costs `P`. A two-year registration followed by a one-year renewal at its
one-year mark therefore totals `3P + 2P = 5P`; one second later it totals `3P + P = 4P`.
The deadline extended is identical in either case. This discontinuity is intentional in the
current floor-based formula, not a calculation error. It is a UX/economic research edge:
wallets should quote at execution time and not promise a price across the boundary. Tests:
`test_renewPriceWei_oneAndTwoYearBoundary` and
`test_renew_twoYearRegistration_{atOneYearRemaining,justUnderOneYearRemaining}`.

## Scope and risk

Paid renewal is not permanent purchase: prepaid sidecar credit is finite, and no stake or bridge
has privileged access to the core. Historical alternatives and current scope are in
[`scope.md`](../scope.md), [`stake.md`](../deferred/stake.md), and [`design-review.md`](../design-review.md).
Pricing and lifecycle cannot be patched through a resolver or sidecar; changes require a new
deployment without automatic state import. Tests establish behavior, not security or demand.
