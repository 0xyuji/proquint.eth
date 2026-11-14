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

## Stake and other discarded directions (footnotes, not current scope)

1. The initial stake sketch was a *permanent-ish purchase backed by a deposit*. That is a
   different economic premise from repeated paid attendance; a finite credit bucket cannot
   guarantee permanence. `ReputationStake` is an isolated **experimental** sidecar that spends
   prepaid ETH on ordinary core renewals, not part of the core rule or a deployment plan.
2. An earlier attached stETH vault and hooks (`StakeVault`, claim/draw paths, pending payee)
   were removed from the core to avoid custody, coupling, and forced external calls. Yield,
   entitlement that follows the token, and keeper assumptions remain sketches, not requirements.
3. The old unsolicited **inbox**/force-accept system was removed. Current `registerReserve` and
   `registerPremium` use a recipient opt-in; standard ERC-721 transfers remain possible and
   `cleanReserve` addresses fully expired junk. Do not revive inbox machinery by default.
4. The bridge is a separate ownership mirror, not a renew authority; the resolver is deployed
   externally, while its default pointer, ID ownership, lifecycle, and pricing remain in the
   immutable core. Neither bridge nor resolver makes core rules upgradeable.

## Risk before any deployment

`Proquint is Registry, Registrar, ERC721` shares state in **one immutable deployment**.
Changing pricing, floor boundaries, consent, expiry, or the transfer fee would require a new
deployment; there is no privileged state import and existing IDs do not transfer automatically.
An external resolver can update record logic but cannot patch core ownership or expiry.
`setDefaultResolver`, `setTokenURI`, `transferOwnership`, and `withdraw` remain powerful
single-owner operations; name-specific resolver settings can also outlive external code changes.
This is research-stage design, **not** an audited, deployable system.

Next review should independently rederive pricing and lifecycle seams (expiry, grace, premium,
renewal cap), and test adversarial ownership/transfers and external resolver failure modes before
freezing core code. Existing tests show behavior, not security proof or product demand.
