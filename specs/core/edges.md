# Core edge review — compact register

**Status: research alpha, not an audit or deployment claim.** Scope: [`../scope.md`](../scope.md).

## Confirmed behavior

| Area | Edge / condition | Current behavior |
| --- | --- | --- |
| IDs | Normalization aliases reversed halves; twins (`P1 == P2`) are unregisterable, including tombstones. | Core state keyed by normalized `bytes4`; ERC-721 boundary `uint256(uint32(ID))` guarded by `_idOf` (no truncation). |
| Availability | Fresh slot (`expiry == 0`) or `now >= expiry + PREMIUM_END`; twins never available. | `available(twin)=false`, `phase(twin)=Reserved`; fresh slots work even on low-timestamp chains. |
| Lifecycle seams | Grace includes exact `expiry + GRACE`; premium is half-open `(grace, grace + premium)`; free at exact `expiry + PREMIUM_END`. | `renew` inclusive through grace; `registerPremium` strict after grace and before premium end; `phase`/`available` agree with gates. |
| Burn wait | `burn` allowed only active or fully free; backdated expiry expresses 15-day wait then 65-day premium. | Known limitation: chains initialized before ~285 days (timestamp arithmetic fallback to expiry `1`); modern chains unaffected. |
| Transfers | Receiver-side fee subtracts from raw expiry; primary locked; self-transfer reverts; resolver travels with token until burn/reclaim. | Fee bounded by `MAX_IDS` days < grace; expired tokens still show raw `ownerOf` but `ownerOfId` is live-only. |
| Burn/refund | Refund quote uses ceiling days, 30-day floor, min with contract balance. | No escrow; `withdraw()` can underfund; ETH-refusing contract reverts nonzero burn payout. |
| Lapsed balances | Fully-free records stay in holder balance until burn or same-ID reclaim. | No permissionless cleanup; holder at `MAX_IDS` cannot free capacity by waiting alone. |
| Reserve delivery | `registerTo` can mint to anyone; no consent gate; premium is self-only. | Attacker pays per name; recipient can burn active/free junk (refund best effort). |
| Twin views | Non-tombstone twin `expiry(bytes4)` returns `0`. | Clients must check `available`/`phase` (`expiry=0` alone is not availability for twins). |
| Difficulty | Dynamic windows: ≥100 adds bit, ≤25 removes, extra windows decay, clamped to admin base/ceiling. | Static `base == max` skips difficulty writes; changing bounds starts a fresh window. |
| Callbacks | Refunds/withdraw/safe transfers/tokenURI are external call surfaces. | State-before-callback; `noBatching` limits commit/register reentry per deployment; renew may be batched. |
| Node adapter | `NodeIndex` caches `bytes32 node → bytes4 id`; indexing is permissionless. | Resolver records are owner-address-scoped; same-address reacquisition can reactivate old records (external policy). |
| Deferred modules | Stake/bridge are optional research artifacts. | No core hooks; deleting them does not change core lifecycle or gas. |

## Research gates before freeze

1. Decide format bit-order/versioning and resolver ownership/epoch policy externally.
2. Finish adversarial callback/commitment models and low-timestamp documented assumptions.
3. External security review and admin posture/timelock decision.
