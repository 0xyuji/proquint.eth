# ReputationStake — optional plain-ETH credit sidecar

**Scope status: deferred composition experiment.** This implementation is historical exploration,
not the agreed core goal, core freeze gate, or deployment plan. Stake-backed “permanent purchase”
is expressly out of scope; changing asset value, renewal prices, liquidity, and solvency prevent a
deposit from guaranteeing permanence. See [`scope.md`](../scope.md).

The motivating idea was a permanent-ish purchase backed by stake; the implemented credit/keeper
mechanism instead pays finite renewals. Those payments **do** count as attendance under the
core's payer-agnostic rule; they cannot guarantee perpetual ownership. See
[`attendance.md`](../economics/attendance.md) before treating this experiment as a permanent-buy mechanism.

**Implementation status: implemented and external, but not selected.**
`src/stake/ReputationStake.sol` is a standalone contract that
holds plain ETH credit per ID and calls the core's already-permissionless entry points. The core has
**no** reference to it: no `Config.stakeVault`, no hook, no try/catch, no extra SLOAD. Deletion test
is structural — remove the sidecar and the core is unchanged.

Supersedes the earlier `StakeVault`/`IStakeVault` stETH design (removed from the tree). The stETH
yield variant is retained only as a deferred option (§8). Registrar-extraction cost, migration
policy, and the research backlog live in [`design-review.md`](../design-review.md) §5–§7.

**One-line design:** prepay ETH credit against an ID, and let the sidecar spend it on the ID's
registration and renewal. The credit is the ID's reputation weight and is bound to the depositor,
not to the token.

---

## 1. Principles

1. **Nothing in the core changes.** Registration and renewal pricing are exactly as documented; the
   sidecar is just another caller of `registerReserve` / `renew`.
2. **No new trust surface.** No custody of yield-bearing assets, no stETH, no swaps, no oracle. The
   worst a broken sidecar can do is fail its own calls.
3. **Credit is prepaid rent, not a claim on the name.** Selling the name does not transfer credit;
   the depositor keeps it and auto-pay stops.
4. **The expiry is the ledger.** A shortfall simply means the caller pays as usual; no debt.

## 2. Architecture

```
Proquint (immutable core: names, ownership, expiry, pricing quotes)
  └── called by ── ReputationStake (external sidecar: plain-ETH credit per ID)
                     ├── registerReserve{value: price}(input, msg.sender)
                     └── renew{value: price}(input)        (permissionless)
```

The sidecar consumes a minimal core surface (`IProquintCore`): `priceWei`, `renewPriceWei`,
`registerReserve`, `renew`, `ownerOf`/`ownerOfId`, `acceptsReserves`, `expiry(uint256)`. All are
public or permissionless on the core, so the sidecar needs no privilege, role, or wiring. `core` is
`immutable` and set at construction (zero address reverts `ZeroAddress`). No core function knows the
sidecar's address.

## 3. API

```solidity
contract ReputationStake is ReentrancyGuardTransient {
    constructor(address core);

    // credit
    function deposit(bytes4 id) external payable;
    function withdraw(bytes4 id, uint256 amount) external;
    function creditOf(uint32 id) external view returns (uint128);
    function creditOwner(uint32 id) external view returns (address);

    // lifecycle entries
    function registerWithStake(bytes32 input) external;
    function renewWithStake(bytes5 input) external returns (uint64 newExpiry);

    // reputation
    function weightOf(bytes4 id) external view returns (uint256);
}
```

All `id` inputs are normalized with `LibProquint.normalize`, so `dabab-babab` and `babab-dabab`
address the same credit bucket. `uint32(ID)` (the normalized id as a `uint32`) is the key for both
mappings.

### Credit

- **`deposit(id) payable`** — adds `msg.value` to the ID's credit. The **first depositor becomes
  `creditOwner`**; that binding never changes afterwards. Only the credit owner may top up: any
  third-party deposit reverts `NotCreditOwner`.
- **`withdraw(id, amount)`** — `creditOwner` only; reverts `InsufficientCredit` above the balance.
  Pays out in ETH before emitting `Withdrawn`.
- **Credit is not a shared pool**: third parties cannot deposit into or withdraw from someone
  else's bucket. A squatter can bind an ID's `creditOwner` with the first deposit, but cannot spend
  it unless they also own the name; the true owner then simply cannot fund that bucket.
- Stored as `uint128`; a deposit that would overflow reverts (`ZeroAmount`, reused as the
  overflow guard).

### `registerWithStake(bytes32 input)`

`input` is `(uint8 yrs ‖ bytes4 id ‖ bytes27 secret)`, the same layout the core's reveal expects.

1. Normalize the ID, decode `yrs` / twin-ness.
2. Require `msg.sender == creditOwner[id]` (`NotCreditOwner`).
3. Require `core.acceptsReserves(msg.sender)` (`RecipientNotOptedIn`). The caller must have called
   `proquint.setAcceptsReserves(true)`. The core only enforces consent when minting to a third
   party; the sidecar enforces it unconditionally as an explicit opt-in to the reserve flow.
4. Quote `core.priceWei(yrs, isTwin)` and debit the credit (`InsufficientCredit` if short).
5. `core.registerReserve{value: price}(input, msg.sender)` — the name is minted **to the depositor**
   as a reserve (no primary is set), so the commitment must already have been made by the caller
   through the core's normal `commit` path.
6. Emit `StakedRegister(id, msg.sender, price)`.

Any core revert (missing/expired commitment, availability, `MAX_IDS`, twin pricing…) bubbles up
unchanged and the whole call — including the debit — reverts. There is no partial spend.

### `renewWithStake(bytes5 input)`

`input` is `(uint8 yrs ‖ bytes4 id)`, matching the core's `renew`.

- **Permissionless**: keepers, the owner, or anyone may call it. It spends the credit bucket of the
  ID, not the caller's funds.
- Requires `creditOwner[id] != 0` and the **raw** `core.ownerOf(tokenId) == creditOwner[id]`
  (`NotDepositorsName` otherwise). Using the raw owner (not `ownerOfId`) is deliberate: the name is
  still renewing in grace when `ownerOfId` has already returned `0`. This is the sale guard: once
  the name moves, auto-pay stops and the depositor can still withdraw.
- **Keeper term limit**: if `msg.sender != creditOwner[id]`, `yrs` must be `1`
  (`KeeperLimitedToOneYear`); only the credit owner may choose a multi-year term.
- Requires a live-or-grace record: `core.expiry(tokenId)` must be neither `0` (free) nor
  `type(uint64).max` (tombstone), else `NotRegistered`. This is defensive: the raw-owner guard
  already fails on a free or tombstoned slot (owner is `0`), so in practice `NotRegistered` is
  unreachable today.
- Quotes `core.renewPriceWei(yrs, remaining, isTwin)` where
  `remaining = expiry > now ? expiry − now : 0`, debits the credit, then calls
  `core.renew{value: price}(input)`.
- Returns / emits the core's new expiry: `StakedRenew(id, price, newExpiry)`, with the normalized ID.

Permissionless auto-pay is therefore just "someone calls `renewWithStake` for a name whose credit is
funded". No scheduler, no owner-only restriction, no core change. A keeper bot can iterate IDs
off-chain (or off events) and call it; if credit is short the call reverts and the name simply
lapses as usual.

### `weightOf(bytes4 id)`

Returns `creditOf[id]` — the ID's unspent prepaid ETH. It declines as renewals draw on it, which is
the intended "spent reputation" reading. It is a view over sidecar state only; the core exposes no
weight.

## 4. Errors and events

| Error | Raised when |
| --- | --- |
| `ZeroAddress` | constructor with `core == 0` |
| `ZeroAmount` | `deposit` of 0, `withdraw` of 0, overflow past `uint128`, or the ETH payout failing |
| `NotCreditOwner` | third-party `deposit`/`withdraw`, or `registerWithStake` from an address that is not `creditOwner[id]` |
| `InsufficientCredit` | debit larger than the bucket (withdraw or either lifecycle entry) |
| `RecipientNotOptedIn` | `registerWithStake` while `core.acceptsReserves(caller)` is false |
| `NotDepositorsName` | `renewWithStake` with no credit owner, or the raw core owner differs |
| `KeeperLimitedToOneYear` | a non-credit-owner calls `renewWithStake` with `yrs != 1` |
| `NotRegistered` | `renewWithStake` on a free slot or a max-expiry tombstone (defensive; the raw-owner guard fires first today) |

`ZeroAmount` is reused for the payout failure and the overflow guard — a naming quirk, not three
distinct semantics.

| Event | Fields |
| --- | --- |
| `Deposited` | `bytes4 indexed id, address indexed owner, uint256 amount` |
| `Withdrawn` | `bytes4 indexed id, address indexed owner, uint256 amount` |
| `StakedRegister` | `bytes4 indexed id, address indexed owner, uint256 price` |
| `StakedRenew` | `bytes4 indexed id, uint256 price, uint64 newExpiry` |

All ID-bearing events emit the **normalized** ID. Events are the integration surface: an indexer
can reconstruct credit per ID from `Deposited`/`Withdrawn`/`StakedRegister`/`StakedRenew` plus the
core's ownership events.

## 5. Entitlement and consent semantics

- **Credit is depositor-bound, fixed at first deposit.** There is no transfer of credit on name
  sale and no way to reassign `creditOwner`. A buyer of a staked name inherits nothing; the seller
  keeps (and can withdraw) the credit.
- **Auto-pay only runs while ownership matches.** The guard is checked per call against the raw
  `core.ownerOf`, so a sale takes effect immediately and grace-period renewal still works. Because
  ERC-721 transfers are also possible while the name is owned, no stale-owner window exists.
- **Staked registration mints to the depositor.** No third-party mint, so the core's
  `UnsolicitedReserve` consent question never arises; the sidecar's own opt-in check is a stricter,
  uniform gate.
- **Only the credit owner can fund or spend.** The first deposit fixes `creditOwner`; later
  `deposit`/`withdraw` calls are credit-owner-only. `registerWithStake` is credit-owner-only;
  `renewWithStake` is permissionless but always draws the depositor's bucket for the depositor's
  name, and non-owner keepers may only extend by one year.
- **Unregistered credit is inert.** Credit may be deposited for any ID, including one nobody owns;
  `renewWithStake` then reverts `NotDepositorsName` and the depositor can withdraw. Credit is never
  lost to the sidecar.
- **No hooks means no lifetime coupling.** `rejectReserve` / `cleanReserve` / `transferFrom` /
  premium reclaims know nothing about the sidecar; leftover credit stays withdrawable by its owner.

## 6. Security notes

- **No core coupling**: the core never calls the sidecar, so a broken or malicious sidecar cannot
  block registration, renewal, transfers, burns, or resolver writes. The reverse-direction risk is
  contained by the guards above.
- **Reentrancy**: all state-changing entries are `nonReentrant` (`ReentrancyGuardTransient`) and
  state is written before the external call (`withdraw` debits then pays; the lifecycle entries
  debit then call the core). The core's `commit`/`register*` paths use a transient `noBatching`
  guard (not a general reentrancy guard).
- **Payout failure** reverts the withdrawal rather than pinning a beneficiary: users retry. There is
  no escrow state machine in the sidecar.
- **Price is quoted, then spent**: the debit uses the core's own quote for the same call, so no
  client-supplied price can be substituted. If the core's pricing changes while a call is in
  flight, the transaction reverts on the debit check rather than underpaying.
- **No admin**: no owner, no pause, no upgrade, no fee. The only privileged roles are the per-ID
  `creditOwner`. The sidecar cannot move user credit.
- **Yield and slashing are absent**, which removes the Lido pause/rate-limit/bunker class of risk
  entirely (that is the trade: no yield, but also no external failure mode).
- **Griefing is limited to bucket squatting**: a third party cannot deposit into or drain an
  existing bucket, so they cannot lock or block a name. The first depositor can bind an ID's
  `creditOwner` before the name's owner does; that credit is unusable unless the depositor also owns
  the name, and it only prevents the owner from funding that particular bucket.

## 7. Test coverage

`test/ReputationStake.t.sol` — 13 tests against the real `Proquint`:

1. `test_deposit_withdraw_onlyCreditOwner` — credit-owner deposit/withdraw, third-party withdraw
   reverts `NotCreditOwner`, balance accounting.
2. `test_registerWithStake_usesCredit` — spends credit, mints a reserve (no primary).
3. `test_registerWithStake_requiresConsent` — reverts `RecipientNotOptedIn` without opt-in.
4. `test_registerWithStake_insufficientCredit` — reverts `InsufficientCredit` on a 1-wei bucket.
5. `test_renewWithStake_permissionlessAutopay` — non-owner keeper extends expiry and debits the quote.
6. `test_renewWithStake_stopsAfterSale` — `NotDepositorsName` after transfer; seller withdraws.
7. `test_renewWithStake_requiresRegistration` — `NotDepositorsName` for a never-registered ID.
8. `test_secondFunder_cannotDepositOrWithdraw` — a third party can neither top up nor withdraw;
   the credit owner can do both.
9. `test_renewWithStake_worksInGrace` — raw-owner check lets a keeper renew after `ownerOfId` is `0`.
10. `test_keeprCannotChooseMultiYear` — keeper gets `KeeperLimitedToOneYear`; credit owner may pick 2.
11. `test_fullLifecycle_registerRenewSell` — commit → staked register → keeper renew → sale stops
    autopay → seller recovers credit.
12. `testFuzz_depositWithdraw_roundTrip` — random deposit/withdraw leaves zero credit/balance.
13. `testFuzz_renewWithStake_chargesQuote` — random credit charges exactly the renew quote (or reverts
    `InsufficientCredit`).

The core's own `test/CoreInvariant.t.sol` continues to cover the lifecycle state machine; the
sidecar adds no core invariants because it changes no core state beyond ordinary calls.

## 8. Deferred / archived options

- **Yield-bearing variant (stETH, rETH, Aave)**: the earlier design held stETH shares per ID,
  converted at Lido's share rate on renewal draws, with a sticky `pendingPayee` fallback for failed
  releases. That requires the *full* deposit to be converted to ETH before it can pay `renew`
  (Lido withdrawals are queued, DEX swaps add slippage), i.e. it trades an external dependency for
  yield. Archived; revive only with a measured case that yield actually covers rent (Q2).
- **Credit that rides the token**: entitlement follows the name via core hooks. Rejected — it
  re-couples the core for a product preference; a buyer who wants credit can be funded directly.
- **`autoRenew` / keeper incentives**: not built. `renewWithStake` is already permissionless, so a
  keeper market can exist without protocol code; a bounty would be a new economic surface.
- **Premium compensation to the lapsed owner**: out of scope (needs a premium split and payout
  path). The depositor's leftover credit remains withdrawable.
- **Refundable deposits / per-user cross-ID positions / L2 mirroring / financialized stake
  tokens**: out of scope.

## 9. Scope fence

A feature belongs in the sidecar only if it (a) needs no core hook or stored core pointer, (b) adds
no custody of a yield-bearing or oracle-priced asset, and (c) keeps the depositor-bound,
per-ID-credit model. Anything else is a product decision to be argued with data first, per
[`scope.md`](../scope.md) (active boundary) and [`design-review.md`](../design-review.md).
