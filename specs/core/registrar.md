# Spec — `Registrar` (`src/Registrar.sol`)

Abstract business end: commit-reveal registration, exponential pricing, premium re-registration,
renewals, reserve burns, and fee custody. Inherits `Config` and writes the shared state directly —
registration is fully inline per path (no `_register`/`_clearRecord` kernel, no separate registrar
contract). The `noBatching` tstore guard applies to `commit` and every `register*` path: at most one
successful guarded call per transaction against this deployment, including pre-committed reveals.
A reverted attempt rolls back its transient write, and another deployment has independent
transient storage.

## Commit-reveal

| Function | Behaviour |
| --- | --- |
| `makeCommitment(bytes4 id, bytes27 secret, address recipient) → bytes32` `view` | `keccak256(abi.encodePacked(normalize(id), secret, recipient, address(this), block.chainid))` — the contract and chain bind the digest to this deployment |
| `commit(bytes32 commitment)` `payable noBatching` | `msg.value >= COMMIT_FEE` (`InsufficientCommitFee`); require the slot is free or its prior commit is older than `MAX_COMMITMENT_AGE` (`CommitmentExists`); store `commitments[commitment] = now`; emit `Committed`; refund excess |
| Reveal check (inline in each `register*`) | recompute the digest, require `committedAt != 0` (`CommitmentTooOld`) before the age checks, then `now <= committedAt + MAX_COMMITMENT_AGE` (`CommitmentTooOld`) and `now >= committedAt + MIN_COMMITMENT_AGE` (`CommitmentTooNew`); delete the commitment |

Reveal window: **25 seconds – 25 minutes**. The commit fee is non-refundable and accrues to
`withdraw()`. Because the digest binds `address(this)` and `block.chainid`, a commitment made for
one deployment/chain cannot be revealed against another. The digest is recomputed at reveal from
the revealed `(id, secret, recipient)`, so a third party holding the secret and recipient can
submit the reveal for that recipient.

## Input encoding

`register*` take `bytes32 input = bytes1(yrs) ++ bytes4(id) ++ bytes27(secret)`.
`renew` takes `bytes5 input = bytes1(yrs) ++ bytes4(id)`.
`_decodeInput` unpacks and normalizes the id; `yrs ∈ [1, MAX_YEARS]` (`InvalidYears`).

## Pricing

- `priceWei(yrs, isTwin) = ((2^yrs) − 1) × PRICE_PER_YEAR` (`× TWIN_MULTIPLIER` if twin) — a **public quote**.
- `renewPriceWei(yrs, remaining, isTwin)`: `floored = remaining / REGISTRATION_PERIOD`,
  `total = floored + yrs`, require `remaining + yrs·PERIOD <= MAX_YEARS·PERIOD` (`InvalidYears`),
  then `((2^total) − (2^floored)) × PRICE_PER_YEAR` (`× TWIN_MULTIPLIER` if twin).
  `remaining = exp > now ? exp − now : 0`.

> **Yearly-renewal activity discount (intentional).** Flooring `remaining` means a renewal made in
> yearly increments is charged only the marginal `≈ PRICE_PER_YEAR` per year, so an N-year name kept
> alive by yearly renewals costs `≈ N × PRICE_PER_YEAR` rather than the upfront `(2^N − 1) ×
> PRICE_PER_YEAR`. This rewards **proof of activity by payment**: someone remembered to return
> and pay the real quote, whether owner, supporter, or keeper. It does not identify the payer
> as a unique human or prove owner intent. Long-term prepayment is **not** discounted. Renewing
> many years at once is still priced by the exponential curve, while any payer can earn the
> lower marginal rate by returning yearly. Documented here so it is not mistaken for a rounding bug.

**Boundary check:** exactly 365 days remaining makes a 1-year extension cost `2P`; one second
less costs `P`. A fresh 2-year term costs `3P`; renewing it for 1 year at the 1-year mark costs
another `2P`, versus `P` one second later. This is paid attendance by **any** payer, not proof
of owner presence. See [`attendance.md`](../economics/attendance.md) for the table, cap and research risk.

## Registration paths

Shared structure: decode → compute price → require payment → **availability gate**
(`now >= _token[tokenId].expiry + PREMIUM_END`, `NameNotAvailable`) → consume commitment → reclaim a
lapsed record in place → assign the packed `_token[]` `Token` struct (a fresh mint writes no resolver
pointer; a reclaim deletes `_resolverOf`) → refund excess. No namehash index is written: the core is
bytes4/tokenId-keyed, and node lookups are
cached on demand in the optional `NodeIndex` adapter. The gate precedes the commitment consumption,
so a doomed reveal (too early, or on a name that is still taken) reverts without burning the commitment.
The commitment recipient is `msg.sender` for `register` and `to` for `registerReserve` /
`registerPremium`, so a commitment made for one recipient cannot be revealed to another.
`registerPremium` has no free-slot gate — its premium-window check (`NameNotAvailable` +
`NotInPremiumPeriod`) plays the same role, also before the commitment is consumed — and is
otherwise identical (the reclaim is unconditional).

| Path | Extra behaviour |
| --- | --- |
| `register(bytes32)` `payable noBatching` | caller's primary must be free (a pointer to a fully-lapsed name self-clears; `_token[0].expiry` is `max`, so an empty pointer falls through); require `_account[msg.sender].balance < MAX_IDS` after reclaim; set `_account[msg.sender].primary`; emit `PrimarySet` |
| `registerReserve(bytes32, address to)` `payable noBatching` | `to != 0` (`ZeroAddress`); **consent gate** — `to == msg.sender \|\| _account[to].accepts` (`UnsolicitedReserve`); no primary set; require `_account[to].balance < MAX_IDS` |
| `registerPremium(bytes32, address to)` `payable noBatching` | `to != 0` (`ZeroAddress`); **consent gate** — `to == msg.sender \|\| _account[to].accepts` (`UnsolicitedReserve`), same as `registerReserve` (this path also writes `to`'s primary); no free-slot gate — requires `_token[tokenId].owner != 0 && _token[tokenId].expiry <= now` (`NameNotAvailable`) and `now ∈ (expiry+GRACE, expiry+GRACE+PREMIUM)` (`NotInPremiumPeriod`) — the window is half-open, so exactly `expiry+GRACE` is still grace and only `renew` is accepted; adds the decaying premium; `to`'s primary must be free (self-id or a fully-lapsed pointer self-clears); unconditional reclaim. |

**Premium surcharge:** `PREMIUM_START × (premiumStart + PREMIUM_PERIOD − now) / PREMIUM_PERIOD`,
decaying `65 ETH → 0`. The full premium accrues to the contract (no split).

**Reclaim block (in place, no burn/mint round-trip):** clear the approval; if the previous owner's
primary pointed at this token, clear it and emit `PrimarySet(prev, 0)`; `--_account[prev].balance`;
emit `Transfer(prev, 0, tokenId)` (or `++_totalSupply` if the slot was fresh). A reclaim also
`delete`s `_resolverOf[tokenId]`; then the new owner writes replace the record. `registerPremium`
always takes this reclaim path, so it always deletes the pointer.

## Renewal

`renew(bytes5)` `payable` — require `exp != 0 && exp != type(uint64).max` (`NotMinted`, no owner SLOAD) and
`now <= _token[tokenId].expiry + GRACE_PERIOD` (`Expired`); compute `remaining`, price, and
`newExpiry = _token[tokenId].expiry + yrs·PERIOD`; write it; emit `Renewed`; refund excess.
Anyone may pay; ownership is unchanged. The cap is checked on raw seconds.

> **Renewal is anchored to `expiry`, not `now`** (ENS-standard). A renewal made during grace
> therefore buys `yrs` from the old deadline, not from the present: renewing at `expiry + GRACE − 1`
> still costs a full year but yields only ≈ `yrs − GRACE` of forward coverage. Renewing *before*
> expiry (or early in grace) maximizes the value; waiting until the end of grace is a deliberate
> value cliff, not a rounding error.

## Reserve burns

`rejectReserve(bytes4 id)` — require `_token[tokenId].owner == msg.sender` (`NotOwner`), not the
caller's primary (`PrimaryLocked`), and the name is **active or fully FREE**
(`exp > now || now >= exp + PREMIUM_END`, `Expired`). Clears the approval and the custom resolver
pointer; decrements the balance and `_totalSupply`; clears `_token[].expiry` and `.owner`; emits
`Transfer(msg.sender, 0, id)`.
No refund. A grace/premium burn is blocked so the owner cannot skip the premium window and
re-register at base price.

`cleanReserve(bytes4 id)` — permissionless. Require `_token[tokenId].owner != 0` (`NotMinted`), not the
holder's primary (`PrimaryLocked`), and the name **fully FREE**
(`now >= exp + PREMIUM_END`, `Expired`). Same burn as `rejectReserve` but keyed off the holder
(`--_account[owner].balance`, `Transfer(owner, 0, id)`). Because a fully-free name is already
re-registrable, this only releases the holder's `MAX_IDS` balance slot — the self-healing
counterpart to `rejectReserve`, so a balance filled with lapsed junk can be cleared without the
holder acting.

## Admin

`withdraw()` `onlyOwner` — emits `FeesWithdrawn` then sends the full balance to `_owner`.
The event precedes the external ETH callback (all state/event effects roll back if the send fails).

## Internal / quote surface

- `_decodeInput(bytes32)` → `(yrs, ID, secret)` — shared by the three register paths.
- `priceWei(yrs, isTwin)` — **public quote**, also used by the three register paths.
- `renewPriceWei(yrs, remaining, isTwin)` — **public quote** (clients/fuzz tests call both directly;
  no hidden one-off internals).
- `_refundExcess(paid, required)` — refunds `paid − required` to `msg.sender` via `SafeTransferLib`.
- `_commitmentOf(ID, secret, recipient)` — the single source of the domain-separated digest.

## Payout policy

- **Revenue** = commit fees (non-refundable) + registration/renewal/premium payments. It accrues to
  the contract balance; there is no split and no automatic distribution.
- **Withdrawal** = `withdraw()` `onlyOwner` transfers the entire balance to the owner and emits
  `FeesWithdrawn(owner, amount)`. No delayed release, no per-name accounting.
- **Excess payments** are refunded immediately to `msg.sender` (`_refundExcess`); if the caller
  rejects ETH the whole call reverts (no swallowed failures).
- **Commit fees are kept even when a reveal later fails** (the fee is for reserving the commitment).

## Integration

- `ERC721.transferFrom` / `Registry.setPrimary` / `Registry.setResolverForId` operate on the same state.
- `BridgeManager` reads `ownerOfId` for authorization.
- Stake/reputation is an external sidecar (`src/stake/ReputationStake.sol`) that calls the
  already-permissionless `registerReserve`/`renew`; the Registrar has no stake hooks.
- Deploy wiring: `Proquint` is the only deployment; there is no `setRegistrar`.
