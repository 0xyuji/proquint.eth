# ReputationStake — optional plain-ETH credit sidecar

**Status: implemented and external.** `src/stake/ReputationStake.sol` is a standalone contract that
holds plain ETH credit per ID and calls the core's already-permissionless entry points. The core has
**no** reference to it: no `Config.stakeVault`, no hook, no try/catch, no extra SLOAD. Deletion test
is structural — remove the sidecar and the core is unchanged.

Supersedes the earlier `StakeVault`/`IStakeVault` stETH design (removed from the tree). The stETH
yield variant is retained only as a deferred option (§8). Registrar-extraction cost, migration
policy, and the research backlog live in [`design-review.md`](design-review.md) §5–§7.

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
`registerReserve`, `renew`, `ownerOfId`, `acceptsReserves`, `expiry(uint256)`. All are public or
permissionless on the core, so the sidecar needs no privilege, role, or wiring. `core` is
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
address the same credit bucket. `uint32(uint4)` is the key for both mappings.

### Credit

- **`deposit(id) payable`** — adds `msg.value` to the ID's credit. Anyone may top up. The **first
  depositor becomes `creditOwner`**; that binding never changes afterwards.
- **`withdraw(id, amount)`** — `creditOwner` only; reverts `InsufficientCredit` above the balance.
  Pays out in ETH before emitting `Withdrawn`.
- **Custody is per-ID and pooled by top-ups**: other funders can add credit that only the first
  depositor can withdraw. That is the reputation mechanic (anyone can sponsor an ID); it is not a
  general deposit account.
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
- Requires `creditOwner[id] != 0` and `core.ownerOfId(id) == creditOwner[id]` (`NotDepositorsName`
  otherwise). This is the sale guard: once the name moves, auto-pay stops and the depositor can
  still withdraw.
- Requires a live-or-grace record: `core.expiry(tokenId)` must be neither `0` (free) nor
  `type(uint64).max` (tombstone), else `NotRegistered`. This is defensive: the ownership guard
  above already fails on a free or tombstoned slot (no live owner can match), so in practice
  `NotRegistered` is unreachable today.
- Quotes `core.renewPriceWei(yrs, remaining, isTwin)` where
  `remaining = expiry > now ? expiry − now : 0`, debits the credit, then calls
  `core.renew{value: price}(input)`.
- Returns / emits the core's new expiry: `StakedRenew(id, price, newExpiry)`.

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
| `NotCreditOwner` | `withdraw` / `registerWithStake` from an address that is not `creditOwner[id]` |
| `InsufficientCredit` | debit larger than the bucket (withdraw or either lifecycle entry) |
| `RecipientNotOptedIn` | `registerWithStake` while `core.acceptsReserves(caller)` is false |
| `NotDepositorsName` | `renewWithStake` with no credit owner, or the core owner differs |
| `NotRegistered` | `renewWithStake` on a free slot or a max-expiry tombstone (defensive; the ownership guard fires first today) |

`ZeroAmount` is reused for the payout failure and the overflow guard — a naming quirk, not three
distinct semantics.

| Event | Fields |
| --- | --- |
| `Deposited` | `bytes4 indexed id, address indexed owner, uint256 amount` |
| `Withdrawn` | `bytes4 indexed id, address indexed owner, uint256 amount` |
| `StakedRegister` | `bytes4 indexed id, address indexed owner, uint256 price` |
| `StakedRenew` | `bytes4 indexed id, uint256 price, uint64 newExpiry` |

Events are the integration surface: an indexer can reconstruct credit per ID from
`Deposited`/`Withdrawn`/`StakedRegister`/`StakedRenew` plus the core's ownership events.

## 5. Entitlement and consent semantics

- **Credit is depositor-bound, fixed at first deposit.** There is no transfer of credit on name
  sale and no way to reassign `creditOwner`. A buyer of a staked name inherits nothing; the seller
  keeps (and can withdraw) the credit.
- **Auto-pay only runs while ownership matches.** The guard is checked per call against
  `core.ownerOfId`, so a sale takes effect immediately. Because ERC-721 transfers are also possible
  while the name is owned, no stale-owner window exists.
- **Staked registration mints to the depositor.** No third-party mint, so the core's
  `UnsolicitedReserve` consent question never arises; the sidecar's own opt-in check is a stricter,
  uniform gate.
- **Anyone can fund; only the depositor can spend.** `deposit` is open, `withdraw` and
  `registerWithStake` are depositor-only, `renewWithStake` is permissionless but always draws the
  depositor's bucket for the depositor's name.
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
  debit then call the core). The core itself is reentrancy-guarded on `commit`/`register`.
- **Payout failure** reverts the withdrawal rather than pinning a beneficiary: users retry. There is
  no escrow state machine in the sidecar.
- **Price is quoted, then spent**: the debit uses the core's own quote for the same call, so no
  client-supplied price can be substituted. If the core's pricing changes while a call is in
  flight, the transaction reverts on the debit check rather than underpaying.
- **No admin**: no owner, no pause, no upgrade, no fee. The only privileged roles are the per-ID
  `creditOwner`. The sidecar cannot move user credit.
- **Yield and slashing are absent**, which removes the Lido pause/rate-limit/bunker class of risk
  entirely (that is the trade: no yield, but also no external failure mode).
- **Griefing**: funding someone else's ID only increases the credit *they* control; it cannot lock,
  drain, or block their name. Deposits are irreversible to the funder, which is a UX fact to state
  in the dapp, not a protocol hazard.

## 7. Test coverage

`test/ReputationStake.t.sol` — 11 tests against the real `Proquint`:

1. deposit/withdraw, including `NotCreditOwner` on a third-party withdraw and balance accounting;
2. `registerWithStake` spends credit and mints a reserve (no primary);
3. `registerWithStake` reverts `RecipientNotOptedIn` without `setAcceptsReserves(true)`;
4. `registerWithStake` reverts `InsufficientCredit` on a 1-wei bucket;
5. `renewWithStake` is callable by a non-owner keeper and extends expiry, debiting exactly the quote;
6. `renewWithStake` reverts `NotDepositorsName` after a sale, and the original depositor can still
   withdraw;
7. `renewWithStake` reverts `NotDepositorsName` for a never-registered ID;
8. fuzz deposit→withdraw round-trip leaves zero credit and zero balance.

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
[`design.md`](design.md) (scope tiers/placement) and [`design-review.md`](design-review.md).
