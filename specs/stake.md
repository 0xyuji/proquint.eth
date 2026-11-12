# Stake module — optional prepaid renewal, rep by ID (research scope)

**Status: module implemented (v0.1 alpha), design doc.** `src/stake/StakeVault.sol` + the frozen
interface in §2 are live; core hooks are opt-in behind `Config.stakeVault` (zero = off). Supersedes the earlier v4
yield-deposit/stake-scope drafts (deleted). Extraction costs and the research/test backlog live in
[`stake-research.md`](stake-research.md); core gas opportunities in
[`gas.md`](gas.md).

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
  └── Registrar (policy layer: price, commit-reveal, calls IStakeVault)
        └── IStakeVault helper (standard interface; holds stETH; per-ID shares)
              └── Lido (submit / getPooledEthByShares / transferShares)
```

- **Registrar sees only `IStakeVault`** — the canonical surface (frozen before code):

```solidity
interface IStakeVault {
    /// @notice Deposit msg.value into `id`'s stake (live owner only).
    function deposit(bytes4 id) external payable;
    /// @notice Deposit existing stETH worth `amountInEth` (rate-limit fallback; Lido's
    ///         allowance is denominated in tokens, not shares).
    function depositStEth(bytes4 id, uint256 amountInEth) external;
    /// @notice Withdraw stETH worth `amountInEth` to the entitled party.
    function withdraw(bytes4 id, uint256 amountInEth) external;
    /// @notice Draw up to `maxStEthIn` (ETH terms) towards a renewal; returns ETH paid.
    ///         Converts at Lido's share rate (shares rounded up), transfers stETH to treasury.
    ///         Callable only by the Proquint deployment.
    function payRenewal(bytes4 id, uint256 maxStEthIn) external returns (uint256 paidEth);
    /// @notice ETH value of the stake (Lido `getPooledEthByShares`, rounds down).
    function valueOf(bytes4 id) external view returns (uint256);
    /// @notice Party entitled to `id`'s remaining stake (record owner, else last owner).
    function entitledOf(bytes4 id) external view returns (address);
    /// @notice Release all of the stake to `entitledOf` — the only release primitive,
    ///         permissionless to trigger; used by the reclaim/burn hooks. A failed transfer
    ///         pins the beneficiary in `pendingPayee` instead of reverting.
    function claim(bytes4 id) external;
    /// @notice The Proquint deployment this vault is bound to.
    function proquint() external view returns (address);
    /// @notice Total shares held across all IDs (nonzero blocks vault rotation).
    function totalSharesHeld() external view returns (uint256);
}
```

`claim(id)` is the one release primitive; register/burn hooks call it and there is no separate
"release". It never touches stETH in the core. **Sticky entitlement:** if a release cannot
transfer (Lido stopped, backend failure), the vault keeps the shares and records
`pendingPayee[id]`; only that party can later claim/withdraw, so a reclaim by someone else can
never inherit the stake. Rounding: deposits credit submit's returned shares; `valueOf` floors;
draws take one extra share when the floored value would land below the quote (protocol-favourable,
capped at the position) and credit exactly the ETH value moved. Withdrawing the full `valueOf`
exits the position entirely (no dust).
- **Registrar policy layer is the design intent**, but the current deployment is one immutable
  `Proquint`; extraction cost is measured in [`stake-research.md`](stake-research.md) §A and the
  alpha decision is recorded there. The helper boundary is the first modular seam and does not
  require extraction.
- One new `Config` word: `stakeVault` (zero = feature off, every hook guarded). First external
  call from core — opt-in, try/catch-contained, deletion test applies (unset it and today's
  behavior is restored).
- Future backends (rETH, Aave) implement the same interface; v1 is stETH only.

## 3. Payment model (simplified from v4)

- `price` for `register*`/`renew` is unchanged (exponential upfront, ~365 szabo/year marginal).
- **Optional stake:** instead of refunding `msg.value − price`, the excess is deposited to the ID's
  stake **only via an explicit call** (`deposit(id) payable`; `depositStEth` for existing stETH).
  Today's refund behavior must never silently change. Deposits require a **live record** and the
  current owner; burned/lapsed slots cannot be funded (prevents orphaned stake).
- **Renewal draw (owner-only):** only the record owner's `renew` may draw the stake;
  permissionless renewers pay ETH and leave the stake untouched (no involuntary liquidation).
  Price is quoted in ETH; the helper transfers
  **stETH** worth exactly that quote to the treasury, converting via Lido's own share rate
  (`getSharesByPooledEth(price)`, rounds up → protocol-favourable, `shares[id] -= ceil`). No DEX,
  no swap, no liquidation — the treasury holds stETH. The caller pays only the shortfall in ETH.
  If the stake cannot cover the price, the draw is skipped and the normal path runs.
- **Rep/weight:** `weight(id) = valueOf(id)` — the stake *is* the signal; it declines as renewals
  draw on it, which is the intended "spent reputation" reading.
- **Withdraw:** the stake is the owner's money — withdraw any amount while the ID is live; no
  floor, no encumbrance. A withdraw that leaves the next renewal uncovered simply means the
  owner pays as usual.
- **Lapse/burn:** remaining stake belongs to the last owner via `claim(id)` (permissionless to
  trigger). A premium re-registration does not inherit it; the newcomer starts at zero — every
  register path calls `claim(id)` for the previous owner **before** the record write, and the
  helper's `lastOwner` covers the `cleanReserve`/never-reclaimed path.
- **Premium compensation to the lapsed owner is out of scope for v1** (needs a premium split and
  its own policy); `claim` already returns the leftover stake. Revisit post-alpha.
- **`autoRenew` is out of scope for v1** (dropped; the renewal entry point remains the only path).
  Revisit only if self-paying names need to stay alive without any caller.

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
| `renew` | quote + draw before the `_token[].expiry` write | caught; pure-payment path runs unchanged |
| `rejectReserve` (owner burn) | release stake to the burner | fallback escrow |
| `cleanReserve` (anyone, fully-free) | `claim(id)` before the record is deleted — burn paths must not leave stake whose `entitledOf` would flip to a later registrant | funds released; burn proceeds even if the helper reverts |
| `transferFrom` / resolver writes / commit-reveal / bridge | none | — |

`lastOwner[id]` (helper storage, only for staked IDs) backs claims after a record is gone.
Burn paths (`rejectReserve`, `cleanReserve`) settle at burn time, so a fresh registration
(`prev_ == 0`) can never inherit stake — this closes the hole the earlier design had, where
`cleanReserve` deleted the record without a reclaim.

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

## 8. Decisions (v0.1 alpha) and open items

Recorded decisions:

- **Registrar modularity:** policy layer by intent, but the alpha deploy stays monolithic (Option 1
  in [`stake-research.md`](stake-research.md) §A.4); extraction to a delegatecall facet (Option 2)
  is the upgrade path only if pricing iterates within a release cycle. The stake helper is the
  first modular seam and needs no extraction.
- **Stake entry:** separate `stake(id) payable` call first (opt-in flags only if the UX demands).
- **Minimum top-up:** none — any amount is valid; small stakes simply carry little weight.
- **Treasury:** receives stETH from renewal draws (no swap); optional Aave parking later.
- **`autoRenew`:** dropped for v1.
- **Premium compensation:** deferred; `claim` returns the leftover stake.

Still open: dapp stake/weight views. Resolved: `stakeVault` stays mutable (rotation is guarded —
new vault must be bound to this deployment and the old vault must hold zero shares); `payRenewal`
rounding is protocol-favourable with one extra share, credited at the moved value.

## Sources

Lido docs/source (`submit` returns shares; `getSharesByPooledEth` rounds up; `getPooledEthByShares`
rounds down; `transferShares`/LIP-11; staking rate limit; pause/bunker; integration guide's
shares-as-primary-balance guidance) · Rocket Pool `RocketTokenRETH` (`getExchangeRate`,
`getEthValue`, `burn` collateral requirement) · Aave v3 docs (scaled balances,
`supply`/`withdraw`, liquidity limits) · ENS docs/forum (permissionless renewals; premium →
100% DAO) · Aavegotchi docs (per-token escrow; 2020 interest-mechanic rollback) · Alchemix docs
(self-repaying loans; withdrawal gated on debt; earmarking/transmuter complexity as the cautionary
tale).

## 9. Math, edges, and invariant coverage

### Coverage maths (all value in the vault, rent drawn at renewal)

Let `S` = staked value, `r` = stETH APY, `P = 365 szabo ≈ 3.65e-4 ETH` (one year's rent). The
vault has no separate yield bucket: value grows at `r` and each renewal draws `min(value, P)`.

- Break-even (self-sustaining) stake: `S* = P / r`.
  | APY | `S*` | 0.02 ETH covers |
  | --- | --- | --- |
  | 1.5% | 0.0243 ETH | 0.82× (depletes) |
  | 1.8% | 0.0203 ETH | ~1.0× |
  | 2.0% | 0.0183 ETH | 1.10× |
  | 2.2% | 0.0166 ETH | 1.21× |
  | 2.5% | 0.0146 ETH | 1.37× |
  | 3.0% | 0.0122 ETH | 1.64× |
- **Exit** after `N` years: `S·(1+r)^N − N·P` (rents already drawn are gone; the remainder is the
  owner's to withdraw, no protocol cut).
- **Burn** (`rejectReserve`) / lapse-then-claim: the *current* value is returned to the holder;
  the same `N·P` has already left. A vested owner never gets principal back for years already
  renewed — the rent was consumed at each boundary.
- If `r < P/S`, principal depletes by `P − S·r` per year; liveness still never depends on yield
  because the caller pays any shortfall.

### Edge behaviour (tested)

| Edge | Behaviour |
| --- | --- |
| stake == price | renewal succeeds with 0 ETH from the caller; position ends at exactly 0 |
| stake == price − 1 wei | caller pays exactly the 1-wei shortfall; position ends at 0 |
| share-rate > 1 | draw may overshoot the quote by at most one share's value; the core clamps the credit to `price`, the treasury receives the moved value |
| multi-year renew | whole marginal price drawn in one go (`yrs=2` in grace = 3 rent units) |
| deposit after expiry | reverts `NameNotLive` — positions can only be funded while the record is live |
| withdraw full `valueOf` | exits the position entirely (no dust) |
| withdraw > value / 0 | `AmountTooLarge` / `NothingStaked` |
| transfer of the name | entitlement follows the live record owner (stake rides the token) |
| lapse, no reclaim | the old owner can still withdraw (`entitledOf` = stored owner) |
| reclaim by outsider | `claim` pays the previous owner before the record write; newcomer starts at 0 |
| failed release (Lido paused) | `pendingPayee` pins the beneficiary; only they can claim later |
| multiple IDs | shares are per ID; one renewal never touches another position |
| share count > uint128 | rejected in `_credit` (Lido caps total shares below 2^128 anyway) |

### Test coverage

- `test/Stake.t.sol` — 20 unit/adversarial tests (ownership, rounding, pause, reclaim/burn claims).
- `test/StakeEdges.t.sol` — 7 boundary tests (exact price, −1 wei, multi-year, overshoot bound,
  exit remainder, zero/invalid amounts).
- `test/StakeInvariant.t.sol` — stateful invariant suite (64 runs × ~2.5k handler calls, 0
  reverts) asserting: `totalSharesHeld == Σ sharesOf`; `stETH.sharesOf(vault) == totalSharesHeld`;
  every non-empty position has a non-zero `entitledOf`.
- Shared fixture: `test/StakeBase.sol` (mock stETH with pause + token-denominated allowances).
- `test/fork/StakeFork.t.sol` — real mainnet Lido (skipped without `L1_RPC_URL`).
