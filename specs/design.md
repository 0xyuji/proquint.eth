# Design — immutable core and composition boundaries

The active design is the immutable naming, lifecycle, and pricing core. Compatibility adapters are
optional. Stake/permanent-buy and bridge systems are deferred composition experiments. The
authoritative scope and non-claims are in [`scope.md`](scope.md); gas specifics in
[`gas.md`](gas.md); research gates and threat model in [`design-review.md`](design-review.md).

## 1. System shape

```
Proquint (non-upgradeable core; no privileged add-on hook)
  = ERC721 (ownership, transfer fee, primary lock)
  + Registry (primary/reserve, resolver pointer, bytes4 views, lifecycle; getNode pure)
  + Registrar (pricing, commit-reveal, premium, renew, burns — the policy layer)
optional compatibility (separate deployments, discovered off-chain):
  NodeIndex (namehash4(id) → id cache; implements INodeSource; node reads in ENS wire format)
  UniversalResolver (records + delegation + ENSIP-10/23; constructed with NodeIndex as nodeSource)
deferred composition experiments (not current scope):
  src/bridge/** (one-way L1 → L2 ownership mirror)
  src/stake/ReputationStake (plain-ETH credit per ID; calls registerReserve/renew)
```

Core principles: one immutable deployment over shared `Config` storage; every check exists exactly
once, inline; **the core gives no external module lifecycle or economic authority**. Standard
ERC-721 receiver callbacks, ETH refunds/withdrawal, and metadata generation are external-call
surfaces and must follow checks-effects-interactions. Public quotes, permissionless renewal, events,
and views are the composition boundary. Economic friction raises bulk-acquisition cost but does not
establish unique humans or prevent address splitting.

## 2. Core model (bytes4-only, two slots per name)

- **ID**: `bytes4`, two halves normalized smaller-first (`dabab-babab == babab-dabab`; twins are
  5× price). `NULL_ID`/`CONTROL_ID` are structural max-expiry tombstones.
- **States**: primary (`primaryOf(owner) == ID`) vs reserve (owned, not primary); one deadline
  `expiry` drives ACTIVE → GRACE (300d) → PREMIUM (65d, decaying 65 ETH→0) → FREE.
- **Primary is transfer-locked**; a transfer charges the receiver a time fee (7d, then 1d/ID,
  capped 255d < grace).
- **Storage** (per name = **2 cold slots ≈ 44.2k**, was 3 ≈ 66.3k):

  | Slot | Content |
  | --- | --- |
  | `_token[tokenId]` | `owner`, `expiry` |
  | `_account[owner]` | `balance`, `primary`, `accepts` |
  | `_totalSupply` + `_owner` | one slot |
  | `_approvals`, `_operatorApprovals`, `_resolverOf` | as-is; `_resolverOf` lazy (`0` = live `defaultResolver`), cleared on reclaim/burn |
  | `commitments[bytes32]` | ephemeral commit-reveal (not node data) |

- **External surface is `bytes4`/`tokenId` only**: ERC-721, `register*`, `renew`, `rejectReserve`,
  `cleanReserve`, `setPrimary`/`clearPrimary`, `primaryOf`, `setAcceptsReserves`/`acceptsReserves`,
  `ownerOfId`, `recordExists`, `resolverOfId`, `setResolverForId`, `expiry`, `phase`, `available`,
  `priceWei`/`renewPriceWei` (public quotes), `makeCommitment`/`commit`, admin, plus `getNode(bytes4)`
  as a **pure** convenience (`namehash4(id)`; no storage, no node state).
- **No core node state**: `_idsByNode`, `ownerOfNode`, `resolverOfNode`, `setResolverForNode` are gone.
  Nothing is keyed by namehash in the core; node reads are an adapter concern (below), node writes are
  id-based. Measured effect: `register` **90,313** (was 113,156; −22.1k SSTORE, −~200 hashing).

## 3. Layer boundaries

| Layer | Boundary rule |
| --- | --- |
| Registrar (policy) | owns pricing/commit-reveal/premium/burns; public `priceWei`/`renewPriceWei` quotes; never calls out |
| NodeIndex (adapter) | caches `namehash4(id) → id`; permissionless `index`/`indexBatch`; reads owner/resolver live from core; writes never touch core |
| ReputationStake (deferred experiment) | owns its credit state; calls public core methods; never writes core state or receives a core call |
| Resolver (separate) | records + delegation; reads `ownerOfNode` from the adapter (id views on the core); data and logic separated |
| Bridge (deferred experiment) | may mirror `ownerOfId`; authority/finality policy remains external |
| ERC-721/refund/metadata callbacks | external calls occur only after relevant state effects; no callback receives policy authority |
| Dapp | reads events + views; operator-configured addresses |

### NodeIndex — namehash-format adapter (implemented, `src/NodeIndex.sol`)

```solidity
interface IIdView {                                       // internal view surface of the core
    function ownerOfId(bytes4 id) external view returns (address);
    function resolverOfId(bytes4 id) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}

contract NodeIndex is INodeSource {
    IIdView public immutable core;
    mapping(bytes32 node => uint32 id) public idOf;
    function index(bytes4 id) external;                   // permissionless, idempotent cache
    function indexBatch(bytes4[] calldata ids) external;  // indexers / registrars
    function getNode(bytes4 id) external pure returns (bytes32);
    function ownerOfNode(bytes32 node) external view override returns (address);
    function resolverOfNode(bytes32 node) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view override returns (bool);
}
```

- Safe without auth: `id → node` is deterministic, the entry never needs invalidation (owner/expiry
  are read live from the core), and indexing a name you do not own grants nothing.
- Cost: one-time ~22.1k `index` write per node-enabled name, **opt-in and permissionless**; the core
  pays nothing. `script/Deploy.s.sol` wires `Proquint → NodeIndex → UniversalResolver`, then
  `setDefaultResolver`.
- Node **writes** stay id-based in the core; `setResolverForNode` is dropped (documented ABI break).

### ReputationStake — retained composition experiment, not current scope

`src/stake/ReputationStake.sol` holds plain ETH credit per ID (`creditOf`, `creditOwner`,
`deposit`/`withdraw`, `registerWithStake`, permissionless `renewWithStake`, `weightOf`). Spec:
[`stake.md`](stake.md).

- **Reputation per ID** = `creditOf[id]` — verifiable, non-transferable, **depositor-bound**
  (`creditOwner` fixed at first deposit).
- **Auto-pay** = anyone (keeper, owner, cron) calls `renewWithStake`, which pays the already-public
  `renew` quote. No core changes, no core reentrancy surface, no disabled-feature gas. It compares
  the **raw** `core.ownerOf(tokenId)` (so grace renewal works), reverts once the name is sold or on
  a short bucket, and non-owner keepers may only extend by one year. Deposits/top-ups are
  credit-owner-only.
- Name-bound entitlement ("credit rides the token") would need core hooks — rejected. A yield-bearing
  variant could be layered inside the sidecar later but needs an ETH exit before it can pay `renew`;
  archived and deferred by scope.
- Gas (estimates, not measured): deposit ≈ 1 SSTORE + event (~25–45k), auto-pay ≈ `renew` + one
  SSTORE (~30–35k).

### Registry + Registrar stay merged

They already share `Config` storage at zero cross-contract cost. Splitting is measured as
**net-negative** (full split +30–70k gas/register; delegatecall facet +3–5% and a frozen layout), so
keep them merged and improve the boundary: id-only ABI, frozen storage layout (new state goes to
sidecars), pure public quotes, no optional-feature pointers, events as the integration surface, and
one immutable-core story (any rules change requires a new deployment; no state-copy API exists).

## 4. Scope tiers

| | **A — Active core research** | **B — Compatibility adapters** | **C — Deferred composition** |
| --- | --- | --- | --- |
| Contents | ID format, ownership, lifecycle, pricing, registration, renewal, burns, resolver pointer | `NodeIndex`, resolver/wallet format support | stake/permanent-buy, auto-pay, identity, privacy, governance, migration, bridge/L2 policy |
| Enforced coupling | none | reads core views; no lifecycle/economic authority | must remain external unless scope is explicitly reopened |
| Core disabled-feature cost | 0 | 0 on registration hot paths | 0 |
| Current research | correctness, pricing, abuse economics, optimization | encoding/node compatibility | none until separately approved |
| Gas evidence | fresh `register` max 89,866 (2-slot floor ≈ 44.2k); controlled A/B in `specs/gas.md` | opt-in adapter costs | not a core metric |

**Verdict:** A is the only active protocol design. B exists to integrate without expanding core
state. C is retained only as research history or composability evidence. Tests:
**291 total = 281 unit + 10 fork** (fork tests skip without `L1_RPC_URL`/`L2_RPC_URL`).

## 5. Placement options (what was considered)

| Placement | Core hooks | Entitlement | Cost when disabled | Verdict |
| --- | --- | --- | --- | --- |
| **P1 — attached stETH vault** (former design) | `claim` on 3 register reclaims + `rejectReserve` + `cleanReserve`; `payRenewal` in `renew` | stake rides transfers; `pendingPayee` pins a failed release | ~5 × 2.1k SLOADs on reclaim/burn, 2.1k on owner renew | correct but most coupled; deleted |
| **P2 — one hook (renew only)** | `payRenewal` in `renew` only; depositor-sticky credit | depositor keeps credit regardless of sale | ~2.1k on owner renew only | superseded by P4: the hook is unnecessary |
| **P3 — fully external, stETH → ETH** | none | wrapper must convert stETH to ETH before `renew{value}` | 0 | rejected: Lido withdrawal is queued; DEX swaps add slippage/oracle/venue risk |
| **P4 — plain ETH credit, fully external** (implemented experiment) | **none** — `renew` is permissionless, so the sidecar calls `proquint.renew{value: price}(input)` itself | prepaid ETH per ID, credit-owner-only; the sidecar checks the raw `ownerOf(tokenId) == creditOwner` before paying (grace-safe) | **0** | retained evidence: no Lido, shares/rounding, core coupling, or yield |

P1's recorded gas (`deposit` 172.7k dominated by Lido `submit`, `payRenewal` 71.5k, `claim` 72.6k;
code now deleted, so unverifiable) explains why P4 was implemented for comparison: the external
asset dependency bought no correctness, only yield whose coverage was unproven. No stake option is
selected in the current scope.

## 6. Deferred / rejected options

- **Core-attached stake module** (`StakeVault`/`IStakeVault`, `Config.stakeVault`, `setStakeVault`,
  5 claim/draw sites, `pendingPayee`, stETH suites) — removed from the tree; the core is back to zero
  add-on coupling. The yield variant is archived and deferred.
- **Inbox / reserve-delivery machinery with force-accept windows** — hostile UX; superseded by the
  consent gate (`setAcceptsReserves`, default off).
- **Name-bound stake entitlement** (credit rides transfers) — needs core hooks for a preference.
- **Subregistries / `defaultSubRegistry = self`** — ownership ambiguity (tempo H-1).
- **Upgradeable registrar via proxy** — replaced by "policy layer, monolithic deploy" (extraction
  measured: facet +1–2 days/+3–5% gas; full split +1–2 weeks/+30–70k gas; see
  [`design-review.md`](design-review.md) §5).
- **Fee/stake registration split, yield harvest caps, `MIN_STAKE` floors, premium split, `autoRenew`**
  — over-built for v1; `renewWithStake` is permissionless, so keepers need no protocol code.
- **Per-ID vault clones / per-user positions** — one shared sidecar is simpler and cheaper.
- **rETH/Aave backends (exit liquidity / no shares view), GHO borrowing** — rejected.
- **L2 stake mirroring, financialized stake positions, refundable/multi-ID credit** — deferred/rejected.
- **Packed `isPrimary` bit, immutable stake pointer** — measured net-negative (see [`gas.md`](gas.md)).
- **Batched `register` reveals** — rejected: every registration needs its own transaction.

## 7. Decision log

### Adopted

- One immutable deployment; **hot paths fully inline** (register/burn/renew/transfer). Shared internal
  helpers are limited to context-free primitives (`_commitmentOf`, `_decodeInput`, `priceWei`,
  `_refundExcess`); `renewPriceWei` is a public quote, not a hidden one-off. Measured: shared tails
  cost ~2.2–2.4k gas per register/transfer/renew/burn vs inlining.
- Packed storage slots; lazy default resolver; `_resolverOf` is cleared on reclaim and both burns.
- **Bytes4-only core + `NodeIndex` adapter** (`src/NodeIndex.sol`): node lookups are opt-in, node
  writes are id-based. Current fresh-register max is **89,866**; storage floor is
  **2 cold slots ≈ 44.2k**.
  Breaking change is alpha-acceptable: node setters are gone, integrators use `setResolverForId`.
- Renewals use a floored-remaining-year marginal quote: a one-year extension costs P with
  <1 year left, 2P at exactly 1 year, 4P at exactly 2 years (P = 365 szabo); the raw-seconds
  cap is checked separately. Premium is half-open; permissionless paid renewal counts as
  attendance, and the receiver-side transfer fee reduces expiry. See `attendance.md`.
- Consent gate (`setAcceptsReserves`) instead of inbox/force-accept machinery.
- **Stake extracted to an external sidecar** (`src/stake/ReputationStake.sol`) and then deferred
  from active scope: plain-ETH credit per ID, credit-owner-only funding, staked registration via
  `registerReserve` (recipient must have
  opted in), permissionless auto-pay via `renew` that stops once the raw owner is no longer
  `creditOwner` (keeper capped at 1 year). No core hook, no
  `Config.stakeVault`, no asset custody.
- Bridge experiment: adapters are gated to the manager and the mirror is push-only; no cross-chain
  authority model is selected for the namespace.

| Decision | Choice | Gate |
| --- | --- | --- |
| Core scope | A (minimal) | implemented research alpha |
| Node/ENS surface | bytes4-only core + permissionless `NodeIndex` reads; id-based writes | implemented compatibility |
| Stake/permanent buy | deferred external composition | not part of core premise or freeze gate |
| Bridge/L2 topology | deferred external composition | select authority/finality model before further design |
| Heavy add-ons | out | evidence + a user for each |
| Admin model | timelock or renounce (`setDefaultResolver` / `withdraw`) | G2 (security) |
| Migration | redeploy + voluntary, paid re-registration (no import API) | Q4 small rehearsal; large-scale gate open |

### Open

- **Premium compensation to the lapsed owner** — deferred (needs a split policy and payout path;
  leftover sidecar credit remains withdrawable).
- **`autoRenew` or permanent purchase** — deferred; public quotes and renewal permit later external
  automation without a core feature.
- **Batched register reveals** — rejected to preserve the registration transaction constraint.
- **Compatibility residual** — node writes are id-based. A new adapter path would be needed only
  if a supported integration could *exclusively* call node setters; none is known. (ENS migration
  note, indexer policy, L2 node reads, and resolver record persistence are closed — see `tasks.md`.)
- **Sidecar discovery** — operator-configured address vs an on-chain registry of sidecars (keep any
  registry off the core).
- **Admin surface** — instant single-owner today; timelock or renounce (G2).

- **Bridge topology** — choose Ethereum-authoritative mirrors, independent per-chain namespaces, or
  an application-selected canonical deployment before bridge work resumes.
- **Registrar extraction (Option 2)** — only if pricing must iterate within a release cycle.
- **Research data** — pricing sensitivity and address-splitting economics (Q1/Q2/Q8/Q9/Q10),
  commit-reveal MEV (Q3), migration rehearsal (Q4), resolver records (Q5), and reserve griefing
  (Q6). These are the gates before the core research phase is complete.

## 8. Reading order

`AGENTS.md` (invariants) → [`scope.md`](scope.md) (active boundary) →
[`README.md`](README.md) (module index) → per-module specs → [`gas.md`](gas.md) (gas) →
[`namehash.md`](namehash.md) (node format + adapter) → [`design-review.md`](design-review.md) (research scope, threat model, extraction cost, barriers to
freeze) → `tasks.md` (state).
