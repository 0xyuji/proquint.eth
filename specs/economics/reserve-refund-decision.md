# Reserve burn refund — implemented policy

**Status: implemented in the research core; not deployment-ready economics.** The refund is
**balance-funded, best effort**, not an escrow. This is a deliberate simplification: the core
tracks no per-ID liability and `withdraw()` still takes the whole balance.

## Current rule (checked against `src/Registrar.sol`, `src/Registry.sol`)

- `registerTo(input, to)` can mint to any nonzero address; there is no recipient opt-in
  (`Account` no longer has an `accepts` field). It does not set `to`'s primary.
- `registerPremium(bytes32 input)` is **self-only by signature**: the caller becomes owner and
  primary. There is no recipient argument, so a third party cannot assign someone else's
  reverse record.
- Only the owner may `burn` an active or fully free reserve; a primary must be cleared
  first, and grace/premium burns remain blocked so the premium window cannot be skipped.
- `refundQuote(id) = max(30, ceil(remaining seconds / 1 day)) × 1 szabo`, where
  `remaining = max(raw expiry − now, 0)`. Twins are unregisterable, and the refund has no
  exponential/premium component. The burn pays `min(quote, address(this).balance)`.
- After an owner burn the record keeps `owner = 0` with a **back-dated expiry**
  `burnedAt + BURN_WAIT − GRACE_PERIOD`. That reuses the standard lifecycle math:
  unavailable through the exact 15-day boundary, then the normal 65-day premium window
  starting one second later, then free. It cannot be renewed.
- No `cleanReserve` or inbox exists in the live core. Lapsed records are cleared by
  owner burn or re-registration of that same ID, not a permissionless cleanup call.
- `refundQuote(bytes4)` exposes the quote; `Burned` emits the paid refund and premium
  start.

## Funding and custody

There is **no escrow**. Registration/renewal payments accrue to the contract balance and
`withdraw()` transfers all of it. A later burn pays the quote only while the balance lasts;
if the owner withdrew first, the payout can be zero while the burn still succeeds. This is the
honest tradeoff of the simplified design.

Developers can fund the treasury and withdraw slowly to cover expected burns; this is
their operational responsibility. The core imposes no withdrawal schedule and no custody
change is proposed here.

## Known limitations (do not overstate)

1. **Not guaranteed.** A full withdrawal can underfund any pending refund; there is no per-ID
   reserve and no solvency invariant.
2. **Floor policy.** The 30-day minimum can exceed the remaining value at the end of a term.
3. **Revert on ETH burn when funded.** A recipient contract that cannot receive ETH cannot
   burn its reserve while the payable refund is nonzero (safe transfer, whole call reverts).
   If the treasury balance is zero, the ETH call is skipped and the burn can succeed.
4. **Reserve spam remains.** Open delivery lets a payer fill a recipient's `MAX_IDS` balance.
   The recipient can burn for a refund but pays gas and waits out the 15-day window.
5. **Premium-after-burn is deliberate.** Burn is not a shortcut to base-price
   re-registration.
6. **Very early chain timestamps are unsupported.** The generic free-slot gate does not
   admit fresh names until `block.timestamp >= PREMIUM_END` (365 days after Unix epoch).
   Before `GRACE_PERIOD - BURN_WAIT` (285 days), the unsigned back-dated expiry also
   saturates to `1` rather than expressing an exact 15-day wait. These dates precede
   ordinary deployed-chain timestamps; a chain initialized near the Unix epoch would need
   a separate lifecycle design.

The archived [`../../research/pq4-review-2026-08.md`](../../research/pq4-review-2026-08.md)
describes a different inbox architecture whose refund was bounded by prepaid coverage. Its
pot-bounty risk is why this note does not claim a funded guarantee.

## Logic review: retained design choices (no change without decision)

- `burn` is allowed on a **fully-free but still-owned** record: it pays the
  30-day floor and restarts a 15-day wait plus 65-day premium window. Re-registration
  without burn would be available immediately. Changing this holder choice
  would change the lifecycle, so it requires a separate decision.
- A funded burn by a contract without a payable receiver reverts, whereas an
  empty treasury skips the transfer and allows the burn. Making payouts pull-based
  would change custody and is not an incidental gas fix.
- `phase()` now keeps a burned name in `BurnWait` at the exact 15-day boundary
  because `registerPremium` requires `now > premiumStart`; the dapp uses `phase()`
  to classify a burned name instead of mistaking its back-dated expiry for an
  ordinary owned grace period. No economic window changed.
