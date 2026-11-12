# Core boundary — bytes4-land core + optional sidecars

**Status: implemented.** The core is **closed, minimal, and bytes4-keyed** and has zero add-on
coupling. Both extractions shipped: the reputation/stake layer as an external sidecar
(`src/stake/ReputationStake.sol`, see [`stake.md`](stake.md)) and ENS node lookups as
`src/NodeIndex.sol`. Design map: [`design.md`](design.md); scope tiers:
[`scope-options.md`](scope-options.md); gas: [`gas.md`](gas.md).

## 1. What changed and why

- Internal keys are `tokenId` (`uint256(uint32(ID))`) everywhere. The core no longer maintains a
  `bytes32 node → tokenId` mapping (`_idsByNode`), which used to cost a cold SSTORE on **every**
  registration (~22.1k) even though most names never use node APIs.
- Node-based entry points (`ownerOfNode`, `resolverOfNode`, `setResolverForNode`) pulled the
  UniversalResolver's auth path into the core and kept node semantics in the name contract. They
  are now an adapter concern.
- The stake layer was extracted earlier (no `stakeVault`, no hooks, no disabled-feature gas).

Principle: **store what the asset needs in bytes4 land; anything addressable by hash is a cache
belonging to an optional adapter.**

## 2. The closed core

Storage (per name = **2 cold slots**, was 3):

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
`renewPriceWei` public), `makeCommitment`/`commit`, admin, plus `getNode(bytes4)` as a **pure**
convenience (`namehash4(id)`, no storage, no node state).

**Removed from core:** `_idsByNode`, `ownerOfNode`, `resolverOfNode`, `setResolverForNode`. No node
reads or writes, no namehash in the hot path.

Measured: `register` **90,313** per call (was 113,156; −22.1k SSTORE, −~200 hashing); storage floor
**2 slots ≈ 44.2k** (was 66.3k). Reclaim/premium/burn paths save the node write too.

Changed ABI (documented break, not silent): node **setters** are gone — integrators use
`setResolverForId`; node **reads** move to the adapter below.

## 3. Sidecar A — ENS node adapter: implemented

`src/NodeIndex.sol` turns hashes into ids:

```solidity
contract NodeIndex {
    IIdRegistry public immutable core;               // ownerOfId + resolverOfId + isApprovedForAll
    mapping(bytes32 node => uint32 id) public idOf;

    function index(bytes4 id) external;              // permissionless, write-once cache
    function indexBatch(bytes4[] calldata ids) external; // indexers / registrars
    function getNode(bytes4 id) external pure returns (bytes32); // namehash4, no storage
    function ownerOfNode(bytes32 node) external view returns (address);
    function resolverOfNode(bytes32 node) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}
```

- `index`/`indexBatch` are safe without auth: `id → node` is deterministic, the entry never needs
  invalidation (owner/expiry are read live from the core), and indexing a name you do not own grants
  nothing.
- Cost: one-time ~22.1k index write per ENS-enabled name, **opt-in and permissionless** — paid only
  by users/indexers who want node lookups. The core pays nothing.
- `UniversalResolver` is deployed against the adapter (it satisfies `IRegistry`); `script/Deploy.s.sol`
  wires it: `Proquint → NodeIndex → UniversalResolver`, then `setDefaultResolver`.
- Node **writes** are id-based in the core (`setResolverForId`); `setResolverForNode` is dropped.
  Integrators that only call node setters must migrate (see §7).

## 4. Sidecar B — reputation + auto-pay (stake): implemented

`src/stake/ReputationStake.sol` holds plain ETH credit per ID and calls the core's permissionless
entry points. Spec: [`stake.md`](stake.md).

```solidity
contract ReputationStake {
    IProquintCore public immutable core;                       // no role, no wiring
    mapping(uint32 id => uint128 amount) public creditOf;
    mapping(uint32 id => address owner)  public creditOwner;

    function deposit(bytes4 id) external payable;              // anyone; first deposit fixes creditOwner
    function withdraw(bytes4 id, uint256 amount) external;      // creditOwner only
    function registerWithStake(bytes32 input) external;         // creditOwner; needs setAcceptsReserves(true)
    function renewWithStake(bytes5 input) external returns (uint64); // permissionless
    function weightOf(bytes4 id) external view returns (uint256);    // == creditOf
}
```

- **Reputation per ID** = `creditOf[id]` (verifiable, non-transferable, depositor-bound).
- **Auto-pay** = anyone (keeper, owner, cron) calls `renewWithStake`; the credit pays the
  already-permissionless `renew`. No core changes, no core reentrancy surface, no disabled-feature
  gas. The call reverts once `core.ownerOfId(id) != creditOwner` (sale guard) or on a short bucket.
- Entitlement is depositor-bound: if the name is sold, the old owner can withdraw the credit and
  the new owner cannot drain it. Name-bound ("credit rides the token") would need core hooks and is
  rejected for that reason.
- A yield-bearing (stETH) variant could be layered inside the sidecar later, but it needs an
  ETH exit before it can pay `renew`; archived/deferred. The core never learns about either.
- Gas: deposit ≈ 1 SSTORE + event (~25–45k), auto-pay ≈ `renew` + one SSTORE (~30–35k) — estimates,
  not measured.

## 5. Registry + Registrar at the same level: what can be done better

They already share `Config` storage with zero cross-contract cost. Splitting them is measured as
**net-negative** (full split +30–70k gas/register; delegatecall facet +3–5% and a frozen layout),
so keep them merged and improve the **boundary**, not the deployment:

1. **Narrow the ABI** — id-based only; done. The merged contract's external surface is small enough
   to audit as one unit.
2. **Freeze the storage layout** — publish a layout contract/version; additions go to new
   sidecars, never to the core mapping set.
3. **Pure quotes instead of policy discovery** — `priceWei`/`renewPriceWei` public (already);
   clients never need to replicate pricing.
4. **No optional feature pointers in core** — satisfied: there is no `stakeVault` field and no
   adapter pointer; sidecars are discovered off-chain or configured in the adapter/client.
5. **Events as the integration surface** — indexers derive node mappings, history, and stake
   state from logs rather than requiring extra storage in the core.
6. **One upgrade-free story** — alpha redeploys + record copy; if ever extracted, the Registrar
   becomes a facet (measured option), not a second deployment.

## 6. Migration and tests

- Breaking change (node APIs) is alpha-acceptable: deploy core + adapter + resolver; copy records
  (`id → owner, expiry, resolver`), drop commitments, redeploy bridge.
- Evidence shipped: `test/NodeIndex.t.sol` (4 tests — permissionless indexing grants nothing,
  node views track lifecycle, unindexed reads zero, batch + approvals); the core invariant suite's
  node check now goes through the adapter (`invariant_nodeIndexConsistent` calls
  `index.getNode`/`index.ownerOfNode` and compares with `ownerOfId`); sidecar tests
  `test/ReputationStake.t.sol` (8 tests). Full suite: **253 tests (244 unit + 9 fork)**.
- Gas evidence: per-call `register` median **90,313**; 2-slot storage floor. The adapter's one-time
  ~22k index write is opt-in and never on the core path.

## 7. Open questions / follow-ups

- ENS node-write migration: integrators calling node setters must move to id setters; needs a
  written migration note for the dapp/any supported integration. Reads via the adapter are preserved.
- Does any supported integration require node writes on-chain (e.g. a resolver that only accepts
  node-based calls)? If so, the adapter needs a delegated-auth path, which re-couples the core.
- Adapter `index` is permissionless; confirm whether a batched indexer is run as an operator service
  or left entirely to users.
- Sidecar discovery: operator-configured address vs on-chain registry of sidecars (keep off the
  core to avoid pollution).
- Resolved: credit entitlement is depositor-bound (implemented); no hooks.
