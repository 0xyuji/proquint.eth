# Design — the whole system and the simplification decisions

One-page map of the design: what the system is, what is core, what is layered on top, and every
significant simplification decision (adopted / rejected / open). Details live in the per-module
specs; gas specifics in [`gas.md`](gas.md); research gates and threat model in
[`design-review.md`](design-review.md).

## 1. System shape

```
Proquint (immutable core, one deployment, zero external calls, no add-on pointer)
  = ERC721 (ownership, transfer fee, primary lock)
  + Registry (primary/reserve, resolver pointer, bytes4 views, lifecycle; getNode pure)
  + Registrar (pricing, commit-reveal, premium, renew, burns — the policy layer)
optional (separate deployments, discovered off-chain):
  NodeIndex (namehash4(id) → id cache; implements INodeSource; node reads in ENS wire format)
  UniversalResolver (records + delegation + ENSIP-10/23; constructed with NodeIndex as nodeSource)
  src/bridge/** (one-way L1 → L2 ownership mirror)
  src/stake/ReputationStake (plain-ETH credit per ID; calls registerReserve/renew)
```

Core principles: one immutable deployment over shared `Config` storage; every check exists exactly
once, inline; **the core makes no external calls and holds no add-on pointer**; stake/reputation is a
sidecar that consumes public quotes and permissionless entry points. The dapp is thin and addresses
are operator-configured.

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
| ReputationStake (sidecar) | owns its credit state; calls `registerReserve`/`renew` with ETH; never writes core state, never receives a core call |
| Resolver (separate) | records + delegation; reads `ownerOfNode` from the adapter (id views on the core); data and logic separated |
| Bridge (separate) | mirrors `ownerOfId` only; no stake state; adapters gated to the manager, push-only (`setOwner`, reserved-id guard) |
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

### ReputationStake — reputation + auto-pay sidecar (implemented)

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
  archived, gated on Q2.
- Gas (estimates, not measured): deposit ≈ 1 SSTORE + event (~25–45k), auto-pay ≈ `renew` + one
  SSTORE (~30–35k).

### Registry + Registrar stay merged

They already share `Config` storage at zero cross-contract cost. Splitting is measured as
**net-negative** (full split +30–70k gas/register; delegatecall facet +3–5% and a frozen layout), so
keep them merged and improve the boundary: id-only ABI, frozen storage layout (new state goes to
sidecars), pure public quotes, no optional-feature pointers, events as the integration surface, and
one immutable-core story (any rules change requires a new deployment; no state-copy API exists).

## 4. Scope tiers (A/B/C)

| | **A — Minimal core** (shipped) | **B — Core + external stake sidecar** (shipped as `ReputationStake`) | **C — Heavy add-ons** (out) |
| --- | --- | --- | --- |
| Contents | names/ownership, lifecycle, pricing, commit-reveal, renew, burns, resolver pointers, bridge | A + optional external contract holding plain-ETH credit per ID; staked registration + permissionless auto-pay + weight/reputation | B + premium sharing, yield (stETH/rETH/Aave), L2 stake mirror, financialized positions |
| Enforced coupling | none | **none** — sidecar calls the already-permissionless `registerReserve` / `renew`; core stores no pointer, executes no hook | more core knowledge of yield/backends |
| Disabled-feature cost | 0 | 0 in the core (not deployed together) | grows with each backend |
| Attack surface | core + bridge | core + bridge + sidecar state (depositor-bound credit); no external asset, no oracle | + oracle/backend/strategy surface |
| Gas evidence | fresh `register` max 89,866 (2-slot floor ≈ 44.2k); controlled A/B in `specs/gas.md` | deposit ~25–45k est., auto-pay ~30–35k est.; no A/B measurement recorded | untested |
| Ops | deploy core (+bridge) | + deploy the sidecar (no wiring, no whitelist); dapp reads its events/views | + backend whitelists, keepers, monitoring |

**Verdict:** A is the product; B is an optional, decoupled sidecar, not part of the core claim; C is
out of scope for v1 (every C item is either unevidenced or complexity without a buyer). Tests:
**291 total = 281 unit + 10 fork** (fork tests skip without `L1_RPC_URL`/`L2_RPC_URL`).

## 5. Placement options (what was considered)

| Placement | Core hooks | Entitlement | Cost when disabled | Verdict |
| --- | --- | --- | --- | --- |
| **P1 — attached stETH vault** (former design) | `claim` on 3 register reclaims + `rejectReserve` + `cleanReserve`; `payRenewal` in `renew` | stake rides transfers; `pendingPayee` pins a failed release | ~5 × 2.1k SLOADs on reclaim/burn, 2.1k on owner renew | correct but most coupled; deleted |
| **P2 — one hook (renew only)** | `payRenewal` in `renew` only; depositor-sticky credit | depositor keeps credit regardless of sale | ~2.1k on owner renew only | superseded by P4: the hook is unnecessary |
| **P3 — fully external, stETH → ETH** | none | wrapper must convert stETH to ETH before `renew{value}` | 0 | rejected: Lido withdrawal is queued; DEX swaps add slippage/oracle/venue risk |
| **P4 — plain ETH credit, fully external** (**chosen**) | **none** — `renew` is permissionless, so the sidecar calls `proquint.renew{value: price}(input)` itself | prepaid ETH per ID, credit-owner-only; the sidecar checks the raw `ownerOf(tokenId) == creditOwner` before paying (grace-safe) | **0** | **best simple self-paying option**: no Lido, no shares/rounding, no core coupling, no yield |

P1's recorded gas (`deposit` 172.7k dominated by Lido `submit`, `payRenewal` 71.5k, `claim` 72.6k;
code now deleted, so unverifiable) is why P4 won: the external asset dependency bought no correctness,
only yield whose coverage was unproven (Q2).

## 6. Deferred / rejected options

- **Core-attached stake module** (`StakeVault`/`IStakeVault`, `Config.stakeVault`, `setStakeVault`,
  5 claim/draw sites, `pendingPayee`, stETH suites) — removed from the tree; the core is back to zero
  add-on coupling. The yield variant is archived/deferred, gated on Q2.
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
- **Stake extracted to an external sidecar** (`src/stake/ReputationStake.sol`): plain-ETH credit per
  ID, credit-owner-only funding, staked registration via `registerReserve` (recipient must have
  opted in), permissionless auto-pay via `renew` that stops once the raw owner is no longer
  `creditOwner` (keeper capped at 1 year). No core hook, no
  `Config.stakeVault`, no asset custody.
- Bridge trust anchor: adapters gated to the manager; mirror is push-only.

| Decision | Choice | Gate |
| --- | --- | --- |
| Core scope | A (minimal) | shipped |
| Node/ENS surface | bytes4-only core + permissionless `NodeIndex` reads; id-based writes | shipped |
| Stake inclusion | external P4 sidecar (plain ETH), research artifact | not part of core premise or deployment gate |
| Heavy add-ons | out | evidence + a user for each |
| Admin model | timelock or renounce (`setDefaultResolver` / `withdraw`) | G2 (security) |
| Migration | redeploy + voluntary, paid re-registration (no import API) | Q4 small rehearsal; large-scale gate open |

### Open

- **Premium compensation to the lapsed owner** — deferred (needs a split policy and payout path;
  leftover sidecar credit remains withdrawable).
- **`autoRenew` as a protocol feature** — not built; any keeper can call `renewWithStake` today.
- **Batched register reveals** — rejected to preserve the registration transaction constraint.
- **Compatibility residual** — node writes are id-based. A new adapter path would be needed only
  if a supported integration could *exclusively* call node setters; none is known. (ENS migration
  note, indexer policy, L2 node reads, and resolver record persistence are closed — see `tasks.md`.)
- **Sidecar discovery** — operator-configured address vs an on-chain registry of sidecars (keep any
  registry off the core).
- **Admin surface** — instant single-owner today; timelock or renounce (G2).

- **Bridge lifecycle fork test** — lapse → re-register → relay is covered (Q7); burn-without-reclaim
  remains unit-only.
- **Registrar extraction (Option 2)** — only if pricing must iterate within a release cycle.
- **Research data** — Q1 pricing/demand, Q2 yield-vs-plain-ETH, Q3 commit-reveal MEV, Q4 migration
  rehearsal, Q5 resolver records across ownership, Q6 reserve griefing, Q8 staked end-to-end cost,
  Q9 credit top-ups, Q10 entitlement/dapp reads. These are the gates before the research phase is
  complete (G1–G6 in `design-review.md`).

## 8. Reading order

`AGENTS.md` (invariants) → [`README.md`](README.md) (module index) → per-module specs →
[`gas.md`](gas.md) (gas) → [`stake.md`](stake.md) (sidecar design) →
[`namehash.md`](namehash.md) (node format + adapter) → [`design-review.md`](design-review.md) (research scope, threat model, extraction cost, barriers to
freeze) → `tasks.md` (state).
