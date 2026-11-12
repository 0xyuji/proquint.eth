# Core boundary — bytes4-land core + optional sidecars

**Status: architecture research.** Proposal for the next redeploy (alpha permits breaking changes):
keep the core **closed, minimal, and bytes4-keyed**; move ENS node compatibility and
reputation/stake to optional sidecars. Design map: [`design.md`](design.md); scope tiers:
[`scope-options.md`](scope-options.md); gas: [`gas.md`](gas.md).

## 1. Problem with the current shape

- Internal keys are `tokenId` (`uint256(uint32(ID))`) everywhere, but the core also maintains a
  `bytes32 node → tokenId` mapping (`_idsByNode`) purely for ENS-style lookups. That costs a cold
  SSTORE on **every** registration (~22.1k) even though most names never use node APIs.
- Node-based entry points (`ownerOfNode`, `resolverOfNode`, `setResolverForNode`) pull the
  UniversalResolver's auth path into the core and keep node semantics in the name contract.
- Stake hooks are attached to the Registrar (5 sites) even though the feature is optional. Every
  reclaim/burn pays a `stakeVault` SLOAD when it is disabled.

Principle: **store what the asset needs in bytes4 land; anything addressable by hash is a cache
belonging to an optional adapter.**

## 2. Proposed closed core

Storage (per name = **2 cold slots** instead of 3):

| Slot | Content |
| --- | --- |
| `_token[tokenId]` | `owner`, `expiry` |
| `_account[owner]` | `balance`, `primary`, `accepts` |
| `_approvals`, `_operatorApprovals`, `_resolverOf` | as today |
| `_totalSupply` + `_owner` | one slot |
| `commitments[bytes32]` | ephemeral commit-reveal (not node data; keep) |

External surface: everything keyed by **`bytes4` ID** — ERC-721, `register*`, `renew`,
`rejectReserve`, `cleanReserve`, `setPrimary`/`clearPrimary`, `ownerOfId`, `resolverOfId`,
`setResolverForId`, `expiry`, `phase`, `available`, pricing quotes (`priceWei` public,
`renewPriceWei` public), `makeCommitment`/`commit`, admin.

**Removed from core:** `_idsByNode`, `ownerOfNode`, `resolverOfNode`, `setResolverForNode`,
`getNode`. No node reads or writes, no namehash in the hot path.

Measured saving (computed from the current per-call numbers): `register` 113,156 → **~91k**
(−22.1k SSTORE, −~200 hashing); storage floor 66.3k → **44.2k**. Reclaim/premium/burn paths save
the node-related work too.

## 3. Sidecar A — ENS node adapter (optional)

A tiny contract that turns hashes into ids:

```solidity
contract NodeIndex is IRegistry {            // IRegistry = ownerOfNode + isApprovedForAll
    IProquintId public immutable core;
    mapping(bytes32 node => uint32 id) public idOf;

    function index(bytes4 id) external {     // permissionless, write-once cache
        idOf[LibProquint.namehash4(id)] = uint32(id);
    }
    function ownerOfNode(bytes32 node) external view returns (address) {
        uint32 id = idOf[node];
        return id == 0 ? address(0) : core.ownerOfId(bytes4(id));
    }
    function resolverOfNode(bytes32 node) external view returns (address) { /* same id view */ }
    function isApprovedForAll(address o, address op) external view returns (bool) {
        return core.isApprovedForAll(o, op);
    }
}
```

- `index` is safe without auth: `id → node` is deterministic, the entry never needs invalidation
  (owner/expiry are read live from the core), and indexing a name you do not own grants nothing.
- Cost: ~22.1k once per ENS-enabled name, paid only by users who want node lookups (or a batched
  indexer). The core pays nothing.
- `UniversalResolver` is deployed against the adapter (it implements `IRegistry`); node-based
  **writes** are id-based in the core (`setResolverForId`), so `setResolverForNode` is dropped —
  a documented compatibility break, not a silent one.
- `getNode` remains available as a **pure** helper on the adapter (`namehash4(id)`), no storage.

## 4. Sidecar B — reputation + auto-pay (stake), fully external

No core hooks, no `Config.stakeVault`, no stETH dependency if we start with plain ETH credit:

```solidity
contract Credit {
    IProquint public immutable core;
    mapping(uint32 id => uint128 amount) public credit;
    mapping(uint32 id => address owner)  public creditOwner;

    function deposit(bytes4 id) external payable;        // any funder; first deposit fixes creditOwner
    function withdraw(bytes4 id, uint256 amount) external; // creditOwner only
    function autoRenew(bytes4 id) external {              // permissionless
        // require core.ownerOfId(id) == creditOwner[id] (no newcomer use)
        // quote price via core.renewPriceWei(yrs=1, remaining, twin)
        // core.renew{value: price}(input); credit -= price
    }
}
```

- **Reputation per ID** = `credit[id]` (verifiable, non-transferable, depositor-bound).
- **Auto-pay** = anyone (keeper, the owner, a cron) calls `autoRenew`; the credit pays the
  already-permissionless `renew`. No core changes, no reentrancy surface in the core, no
  disabled-feature gas.
- Entitlement: `creditOwner` is fixed at first deposit; if the name is sold, the old owner can
  withdraw the credit and the new owner cannot drain it; `autoRenew` stops once ownership differs.
  If reputation should follow the name instead, use a hook-based module (current P1) — a product
  choice, not a core requirement.
- Yield variant (stETH) can be layered inside the same sidecar later; the core never learns about
  it. Gas: deposit ≈ 1 SSTORE + event (~25–45k), auto-pay ≈ renew + one SSTORE (~30–35k).

## 5. Registry + Registrar at the same level: what can be done better

They already share `Config` storage with zero cross-contract cost. Splitting them is measured as
**net-negative** (full split +30–70k gas/register; delegatecall facet +3–5% and a frozen layout),
so keep them merged and improve the **boundary**, not the deployment:

1. **Narrow the ABI** — id-based only (remove node APIs); the merged contract's external surface
   becomes small enough to audit as one unit.
2. **Freeze the storage layout** — publish a layout contract/version; additions go to new
   sidecars, never to the core mapping set.
3. **Pure quotes instead of policy discovery** — `priceWei`/`renewPriceWei` public (already);
   clients never need to replicate pricing.
4. **No optional feature pointers in core** — no `stakeVault` field; sidecars are discovered
   off-chain or configured in the adapter/client, not stored in the name contract.
5. **Events as the integration surface** — indexers derive node mappings, history, and stake
   state from logs rather than requiring extra storage in the core.
6. **One upgrade-free story** — alpha redeploys + record copy; if ever extracted, the Registrar
   becomes a facet (measured option), not a second deployment.

## 6. Migration and tests

- Breaking changes (node APIs, `stakeVault`) are alpha-acceptable: redeploy core + adapter +
  sidecar; copy records (`id → owner, expiry, resolver`), drop commitments, redeploy bridge.
- New tests required: bytes4-only invariant (no node mapping in core); adapter equivalence
  (`ownerOfNode(node) == ownerOfId(id)` after `index`); sidecar auto-pay/withdraw/entitlement;
  gas snapshot proving `register` ≈ 91k and zero disabled-feature cost.

## 7. Open questions

- ENS compatibility: integrators calling node setters must migrate to id setters; is that
  acceptable for the alpha? (Reads via the adapter are preserved.)
- Does any supported integration require node writes on-chain (e.g. a resolver that only accepts
  node-based calls)? If so, the adapter needs a delegated-auth path, which re-couples the core.
- Credit entitlement: depositor-bound (simple, recommended) vs name-bound (needs hooks).
- Sidecar discovery: operator-configured address vs on-chain registry of sidecars (keep off the
  core to avoid pollution).
