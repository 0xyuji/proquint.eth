# Stake module — optional prepaid renewal, rep by ID (research scope)

**Status: design only, nothing implemented (v0.1 alpha).** Replaces `yield-deposit.md` and
`stake-scope.md` (merged, simplified, re-checked). Extraction costs and the research/test backlog
live in [`stake-research.md`](stake-research.md).

**One-line design:** registration and renewal pricing stay exactly as today; *optionally*, value
above the required price is kept as an ID-bound stETH stake. The stake is the ID's
reputation/weight, and if it covers the next renewal, the renewal draws from it (self-paying).
Anything the stake can't cover is paid by the caller as usual.

---

## 1. Principles

1. **Optional overlay, never a replacement.** With the module disabled the system is byte-identical
   to today. Pay-as-you-go at the floor (~365 szabo/year via marginal renewal) remains the
   default; self-payment is only *how the same bill is settled*.
2. **Minimum moving parts.** Core `Proquint` stays immutable; the Registrar is the replaceable
   pricing/router layer (it only knows *how much* to charge and *where* to send stake); a standard
   helper contract manages the underlying asset. Asset handling is not in the core.
3. **The expiry is the ledger.** No debt accounting, no synthetic, no liquidation: a stake shortfall
   just means the caller pays the rest, then ordinary grace.

## 2. Architecture

```
Proquint (immutable: names, ownership, expiry, resolver)
  └── Registrar (replaceable/router: price, commit-reveal, calls IStakeVault)
        └── IStakeVault helper (standard interface; holds stETH; per-ID shares)
              └── Lido (submit / getPooledEthByShares / transferShares)
```

- Registrar sees only `IStakeVault`: `deposit(id) payable`, `payRenewal(id, amountInEth)`,
  `withdraw(id, amountInEth)`, `valueOf(id)`, `ownerOfClaim(id)`. It never touches stETH.
- One new `Config` word: `stakeVault` (zero = feature off, every hook guarded). First external
  call from core — opt-in, try/catch-contained, deletion test applies (unset it and today's
  behavior is restored).
- Future backends (rETH, Aave) implement the same interface; v1 is stETH only.

## 3. Payment model (simplified from v4)

- `price` for `register*`/`renew` is unchanged (exponential upfront, ~365 szabo/year marginal).
- **Optional stake:** instead of refunding `msg.value − price`, the excess can be deposited to the
  ID's stake (`register*`/`renew` take an opt-in flag, or a separate `stake(id)` call; explicit,
  never implicit — today's refund behavior must not silently change).
- **Renewal draw:** if the ID's stake covers the price, the helper pays it (stETH to treasury);
  the caller pays only the shortfall. Otherwise normal payment. One draw, no harvest cap, no
  yield/principal split, no basis bookkeeping.
- **Rep/weight:** `weight(id) = valueOf(id)` — the stake *is* the signal; it declines as renewals
  draw on it, which is the intended "spent reputation" reading.
- **Withdraw:** the stake is the owner's money — withdraw any amount while the ID is live; no
  floor, no encumbrance. A withdraw that leaves the next renewal uncovered simply means the
  owner pays as usual.
- **Lapse/burn:** remaining stake belongs to the last owner (`claim(id)`, permissionless to
  trigger, pays the recorded last owner). A premium re-registration does not inherit it; the
  newcomer starts at zero (force-release before the record write — the reclaim block already has
  `prev_`, plus `lastOwner` for the `cleanReserve`/never-reclaimed path).
- Premium compensation to the lapsed owner is **out of scope for v1** (needs a premium split and
  its own policy); `claim` already returns the leftover stake.

## 4. Asset backend (stETH, verified)

Holding stETH directly is Lido's own recommended pattern ("use shares as the primary balance
unit") and needs no shares↔assets conversion:

| Call | Use |
| --- | --- |
| `submit(referral) payable → (uint256 shares)` | entry; **returns shares minted** |
| `transferSharesFrom(from, shares)` | second entry path: accept existing stETH (no submit) |
| `getPooledEthByShares(shares) view` | `valueOf`; rounds **down** |
| `getSharesByPooledEth(eth) view` | only for display/quotes; rounds **up** |
| `transferShares(to, shares)` | exits/withdrawals, rebase-agnostic |

Accounting: `shares[id]` (uint128, one slot). No basis needed — value is derived, payments are
direct. Rounding is neutralized by always crediting submit's returned shares and quoting exits in
shares.

Operational edges (must be handled): Lido's **24h staking rate limit** can revert `submit` (hence
the `transferSharesFrom` path), and **pause/bunker mode** delays exits (tolerable: withdrawals
deliver stETH, not ETH; no swap anywhere).

Deferred backends: **rETH** — same shape (`getExchangeRate`, `getEthValue`) but `burn` reverts
when collateral is insufficient (frequently near zero) → needs a swap fallback → new moving part.
**Aave** — `aWETH` is a scaled balance with no per-unit shares view, so it needs per-ID balances
or an ERC-4626 wrapper. Recommended Aave use in v1: park the **treasury's stETH** (optional,
zero impact on stake accounting; withdraw may revert on thin liquidity, so never a liveness
input).

## 5. Core hooks (verified against current code)

| Site | Hook | If the helper reverts |
| --- | --- | --- |
| `register` / `registerReserve` / `registerPremium` reclaim blocks (`prev_` already read) | release/claim before the record write | funds stay claimable; registration proceeds |
| `renew` | quote + draw before `_expiryOf` write | caught; pure-payment path runs unchanged |
| `rejectReserve` (owner burn) | release stake to the burner | fallback escrow |
| `cleanReserve` (anyone, fully-free) | **none** — `claim(id)` survives the burn; `lastOwner` in the helper prevents stranding | — |
| `transferFrom` / resolver writes / commit-reveal / bridge | none | — |

`lastOwner[id]` (helper storage, only for staked IDs) is required because `cleanReserve` deletes
the record without a reclaim — the v4 claim that `prev_` is always enough was wrong.

## 6. Invariants

1. With `stakeVault == 0`, core behavior is unchanged (including excess refunds).
2. `shares[id]` is the only per-ID stake state; `valueOf` is monotone in shares and never exceeds
   the helper's actual stETH (Lido's view).
3. No register path completes with a funded, unclaimed stake that its last owner cannot withdraw
   (release or `claim` always available).
4. `renew` never reverts *because of* the helper.
5. Drawing a renewal moves ≤ the quoted price out of the stake; nothing is swept implicitly.
6. Remaining stake is always the last owner's; a newcomer never inherits it.

## 7. Out of scope (scope fence)

No fee/stake split (the big v4 simplification), no yield harvest/`MIN_STAKE` floor, no debt or
synthetic against stake, no liquidations, no per-user (cross-ID) positions, no second asset per
vault in v1, no L2 mirroring of stake, no premium split (v1), no financialized stake tokens.
A feature belongs only if it keeps §1's optional/overlay property and §2's thin-Registrar shape.

## 8. Open decisions

- **Registrar replaceability.** Today `Proquint is Registry, Registrar, ERC721` is one immutable
  deployment — "updatable registrar" is a *new* requirement (extract Registrar into its own
  contract, or a migration path). The design only assumes the router boundary (Registrar knows
  price + `IStakeVault` address); it does not assume a live upgrade mechanism. Decide before
  implementation.
- `stake(id)` as a separate call vs an opt-in flag on `register*`/`renew` (recommended: separate
  call first; flags later only if UX demands).
- Whether a small **minimum top-up** exists at all (recommended: none — any amount is valid; the
  weight is just small).
- Treasury destination for drawn stETH (treasury address vs Aave parking).
- Premium compensation policy (deferred).
- Fuzz targets: draw ≤ price; helper-revert fallback; `claim` after every reclaim/burn path;
  deletion test with `stakeVault = 0`.

## Sources

Lido docs/source (`submit` returns shares; `getSharesByPooledEth` rounds up; `getPooledEthByShares`
rounds down; `transferShares`/LIP-11; staking rate limit; pause/bunker; integration guide's
shares-as-primary-balance guidance) · Rocket Pool `RocketTokenRETH` (`getExchangeRate`,
`getEthValue`, `burn` collateral requirement) · Aave v3 docs (scaled balances,
`supply`/`withdraw`, liquidity limits) · ENS docs/forum (permissionless renewals; premium →
100% DAO) · Aavegotchi docs (per-token escrow; 2020 interest-mechanic rollback) · Alchemix docs
(self-repaying loans; withdrawal gated on debt; earmarking/transmuter complexity as the cautionary
tale).
