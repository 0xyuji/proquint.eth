# Reserve consent and rejection refunds — open design

The proposed direction is: self-registration sets primary; registration for another
recipient creates a reserve (the recipient may select it as primary later). Remove the
recipient opt-in for unsolicited reserve registration; do **not** allow an unrelated
caller to set a recipient's primary through `registerPremium`. The current contracts
have **not** adopted either change yet: `registerReserve` and `registerPremium` both
require recipient consent when payer and recipient differ.

The proposed rejection policy is a payment to a recipient who rejects a name they
did not want, with at least one month of value, forfeiture of the rejected holder's
grace/premium rights, and a short waiting period before premium or availability.
This is a change to the immutable core's accounting **and** lifecycle; it cannot
be safely implemented merely by sending ETH inside `rejectReserve`.

## Decisions required before implementation

1. **Refund entitlement:** owner on burn, original payer, or a split? Should the
   same rule apply to voluntary self-registered reserves, transferred names and
   permissionless cleanup? A guaranteed month for *any* burn can be farmed by
   self-registration and immediate rejection unless the payout is bounded by
   money deposited specifically for that ID.
2. **Formula and units:** define remaining-time value by day, whether the 5× twin
   multiplier and exponential prepaid years are refundable, rounding, and how a
   30-day floor interacts with less than 30 days of remaining coverage. Specify
   the fraction of premium proceeds owed to the rejecting owner, if any.
3. **Funding and custody:** current registration/renewal payments accrue to the
   owner and `withdraw()` transfers the entire contract balance. A refundable
   balance requires per-ID liabilities, a protected aggregate reserve, and
   withdrawal limited to surplus. No payout may draw from another token's funds.
4. **Lifecycle:** choose an exact delay (7, 30, or another number of days), who may
   claim/register during it, whether any original commitment remains valid, and
   the precise moment premium begins/ends. An immediate burn currently sets
   expiry to zero and makes the name available at base price; an auto-premium
   path needs its own explicitly stored deadline/phase and tests at every boundary.
5. **Transfer and repeated registration:** specify whether escrow follows the ID,
   how transfer's expiry fee reduces refundable coverage, and what happens to
   unused liability at expiry, reclaim or permissionless cleanup.

The archived [`../../research/pq4-review-2026-08.md`](../../research/pq4-review-2026-08.md)
described a **different inbox architecture**: refund was bounded by that name's
remaining prepaid coverage; withdrawal could not spend reserved liabilities.
Its old `refund == 0` burn and cleaner split are evidence of the pot-bounty
risk, **not** live economics or an implementation to copy into the current core.

Until these choices are explicit, the live no-refund burn and recipient-consent
gate remain unchanged. Do not advertise the proposed refund or consent removal as
implemented.
