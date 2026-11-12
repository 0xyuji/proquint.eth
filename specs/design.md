# Design — the whole system and the simplification decisions

One-page map of the design: what the system is, what is core, what is layered on top, and every
significant simplification decision (adopted / rejected / open). Details live in the per-module
specs; gas specifics in [`gas.md`](gas.md).

## 1. System shape

```
Proquint (immutable core, one deployment, zero external calls)
  = ERC721 (ownership, transfer fee, primary lock)
  + Registry (primary/reserve, resolver pointer, bytes4 views, lifecycle; getNode pure)
  + Registrar (pricing, commit-reveal, premium, renew, burns — the policy layer)
optional (separate deployments, no core pointer):
  NodeIndex (namehash4(id) → id cache; ENS reads for UniversalResolver)
  UniversalResolver (records + delegation + ENSIP-10/23; reads NodeIndex)
  src/bridge/** (one-way L1 → L2 ownership mirror)
  src/stake/ReputationStake (plain-ETH credit per ID; calls registerReserve/renew)
```

Core principles: one immutable deployment over shared `Config` storage; every check exists exactly
once, inline; **the core makes no external calls and holds no add-on pointer**; stake/reputation is a
sidecar that consumes public quotes and permissionless entry points. Dapp is thin and addresses are
operator-configured.

## 2. Core model

- **ID**: `bytes4`, two halves normalized smaller-first (`dabab-babab == babab-dabab`; twins are
  5× price). `NULL_ID`/`CONTROL_ID` are structural max-expiry tombstones.
- **States**: primary (`primaryOf(owner) == ID`) vs reserve (owned, not primary); one deadline
  `expiry` drives ACTIVE → GRACE (300d) → PREMIUM (65d, decaying 65 ETH→0) → FREE.
- **Primary is transfer-locked**; a transfer charges the receiver a time fee (7d, then 1d/ID,
  capped 255d < grace).
- **Storage** is packed: `Token{owner, expiry}` and `Account{balance, primary, accepts}` one slot
  each; `_totalSupply(uint32)` + `_owner` share a slot; **2 cold slots per name** (no node mapping);
  `_resolverOf` is lazy (`0` = use `defaultResolver`).

## 3. Layers and their boundaries

| Layer | Boundary rule |
| --- | --- |
| Registrar (policy) | owns pricing/commit-reveal/premium/burns; public `priceWei`/`renewPriceWei` quotes; never calls out |
| NodeIndex (adapter) | caches `namehash4(id) → id`; permissionless `index`/`indexBatch`; reads owner/resolver live from core; writes never touch core |
| ReputationStake (sidecar) | owns its credit state; calls `registerReserve`/`renew` with ETH; never writes core state, never receives a core call |
| Resolver (separate) | records + delegation; reads `ownerOfNode` from the adapter (id views on the core); data and logic separated |
| Bridge (separate) | mirrors `ownerOfId` only; no stake state |
| Dapp | reads events + views; operator-configured addresses |

## 4. Decision log

### Adopted
- One immutable deployment; **hot paths fully inline** (register/burn/renew/transfer). Shared
  internal helpers are limited to context-free primitives (`_commitmentOf`, `_decodeInput`,
  `priceWei`, `_refundExcess`); `renewPriceWei` is a public quote, not a hidden one-off. Measured:
  shared tails cost ~2.2–2.4k gas per register/transfer/renew/burn vs inlining.
- Packed storage slots; lazy default resolver; `_resolverOf` survives burns.
- **Bytes4-only core + `NodeIndex` adapter** (`src/NodeIndex.sol`): `_idsByNode`/`ownerOfNode`/
  `resolverOfNode`/`setResolverForNode` removed from `Config`/`Registry`; `getNode` stays as a pure
  convenience. Node reads go through the permissionless adapter (one-time ~22.1k index write, opt-in);
  node writes are id-based. Measured: `register` **90,313** (was 113,156), storage floor **2 cold
  slots ≈ 44.2k** (was 3). ABI break: node setters are gone — integrators use `setResolverForId`.
- Renewals marginal (yearly renewals cost ~365 szabo/yr); premium half-open window; permissionless
  renewal; receiver-side transfer fee. Permissionless renewal is what makes the external sidecar
  possible at all.
- Consent gate (`setAcceptsReserves`) instead of any inbox/force-accept machinery.
- **Stake extracted to an external sidecar** (`src/stake/ReputationStake.sol`): plain-ETH credit per
  ID, **depositor-bound** (`creditOwner` fixed at first deposit), staked registration via
  `registerReserve` (caller must have opted in), permissionless auto-pay via `renew` that stops as
  soon as `ownerOfId != creditOwner`. No core hook, no `Config.stakeVault`, no asset custody.
- Bridge trust anchor: adapters gated to the manager; mirror is push-only (`setOwner`, `id != 0`).

### Rejected (with reasons)
- Inbox / reserve-delivery machinery with force-accept windows — hostile UX; superseded by consent gate.
- Subregistries and `defaultSubRegistry = self` — ownership ambiguity (tempo H-1).
- Upgradeable registrar via proxy — replaced by "policy layer, monolithic deploy" (extraction
  measured: facet +1–2 days/+3–5% gas; full split +1–2 weeks/+30–70k gas; see
  [`stake-research.md`](stake-research.md)).
- **Core-attached stETH stake module** (`StakeVault` + `IStakeVault`, `Config.stakeVault`, claims on
  4 register/burn paths, owner-only `payRenewal`, `pendingPayee`): cost recorded at the time
  (`deposit` 172.7k, dominated by Lido `submit`), plus ~5 × 2.1k SLOADs when disabled and a
  permanent external dependency. Removed
  in favour of the hook-free ETH credit sidecar; the yield variant is archived/deferred.
- Name-bound stake entitlement (credit rides transfers) — needs core hooks for a product preference.
- Fee/stake registration split, yield harvest caps, `MIN_STAKE` floors, premium split,
  `autoRenew` — over-built for v1 (see [`stake.md`](stake.md)).
- Per-ID vault clones, per-user positions — one shared sidecar is simpler and cheaper.
- rETH/Aave as stake backends (exit liquidity / no shares view); GHO borrowing.
- Packed `isPrimary` bit, immutable stake pointer — measured net-negative (see [`gas.md`](gas.md)).

### Open
- Premium compensation to the lapsed owner (deferred; leftover credit remains withdrawable).
- `autoRenew` as a protocol feature (not built; any keeper can call `renewWithStake` today).
- Batched register reveals (~21k intrinsic per extra name; needs security review).
- ENS node-write migration note for the dapp/integrators (`setResolverForNode` → `setResolverForId`);
  node reads are covered by `NodeIndex`.
- Registrar extraction (Option 2) if pricing must iterate within a release cycle.
- Q1–Q3 research data (pricing demand, stake longevity, commit-reveal MEV); Q4 migration rehearsal.

## 5. Reading order

`AGENTS.md` (invariants) → `specs/README.md` (module index) → per-module specs →
[`gas.md`](gas.md) (gas) → [`stake.md`](stake.md) + [`stake-research.md`](stake-research.md)
(sidecar design & backlog) → [`design-review.md`](design-review.md) (research scope, threat model,
barriers to freeze) → `tasks.md` (state).
