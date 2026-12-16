# Bridge — deferred one-way mirror research

**Scope status: deferred experiment; not core or a freeze gate.** No Ethereum/L2 authority model
is selected yet. See [`../scope.md`](../scope.md). The core has no bridge hooks; deleting this
package does not change naming, lifecycle, or core gas.

## Current shape (L1 → L2 mirror only)

- `BridgeMessage`: `op=uint8(0) SET_OWNER`, `id=bytes4`, `to=address`; encoded with `abi.encode`.
- `BridgeManager` (L1): immutable `registry` (`ownerOfId`), mutable `owner`; `chains[chainId] =
  {adapter,target,extra}`; `setChain/removeChain` admin; `bridge` requires non-zero `to`,
  configured route, and caller == manager owner or L1 live owner; forwards `msg.value`;
  emits `Bridged(canonicalId, chainId, to, caller)`. Canonicalizes `id` before encode/emit.
  `setChain` requires an adapter contract. `quoteBridge` mirrors validation and encodes the same
  canonical payload.
- `OPStackAdapter`: manager-only; wraps payload for `onL1Message(bytes)`; requires
  `msg.value == 0` (L2 entry is non-payable and OP forwards value), uint32 `minGasLimit`.
- `GenericMessengerAdapter`: manager-only; forwards `msg.value` through `IMessenger`; `extra`
  unused; quotes `0`.
- `L2Bridge` (L2): authenticates via `msg.sender == l2Messenger` plus OP
  `xDomainMessageSender()` or generic `(srcChainId, srcSender)` equal to configured L1 values;
  applies only `SET_OWNER`; canonicalizes `id` before `L2Registry.setOwner` and event.
  Admin setters require non-zero; messenger/registry setters require contracts and emit
  `RegistryUpdated` on registry changes.
- `L2Registry`: minimal `id → owner` + local `node → id` cache. `setOwner` is bridge-only;
  normalizes `id`; rejects zero `to` and **all twin IDs** (including both tombstones); emits
  `OwnerSet`. Mirror entries cannot be reset to unowned by design.

## Invariants / known gaps

- One-way only; L1 is authoritative. L2 owners are resolution-mirror state, never L1
  authorization. No nonce/sequence/finality in the payload: a delayed older message can overwrite
  a newer L2 owner (experimental mirror; not a safe cross-chain authority).
- Manager owner can bridge any ID (including currently unowned/lapsed ones); recipients can be
  overwritten by later L1 messages. `L2Registry` cannot clear an entry to zero owner.
- Stale mirror reads are expected until an L1 update is relayed; L2 has no expiry/lifecycle.
- `test/Bridge.t.sol` (30 tests) covers manager/admin edges, normalization, adapter auth/value/gas
  guards, L2 constructor/admin guards, generic/OP routes and twin rejection;
  `test/fork/BridgeFork.t.sol` (10 tests) covers real OP Stack transport when RPC env is set.

## Better research path (before any bridge is selected)

1. Decide authority topology first: Ethereum-authoritative mirror vs independent per-chain
   namespaces vs app-selected canonical deployment (scope open decision).
2. If mirroring: prefer nonce/epoch per ID or L1 block hash/state commitment in messages to reject
   stale overwrites; consider read-only offchain/CCIP-read or proof-based resolution instead of
   pushing every ownership update on-chain.
3. Do not add L2→L1 authority or hook core lifecycle/renewal without a scope decision; bridge
   policy remains an external adapter concern.
4. Add adversarial tests for replayed/stale/out-of-order messages and chain reorg behavior before
   any deployment claim.
