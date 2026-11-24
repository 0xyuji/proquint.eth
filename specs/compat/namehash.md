# Spec — Node format, `INodeSource`, and `NodeIndex`

**What a “node” is.** `node` is the output of the ERC-137 `namehash` algorithm:

```
node("")     = 0x00…00 (32 zero bytes)
node(name)   = keccak256(node(parent) || keccak256(label))
```

It is simply a `bytes32` hash used as a lookup key. History: specified by **Nick Johnson** in
**ERC-137, 2016-04-04** (Final); ENS launched on mainnet in **2017**. `node` is not an ENS
registry, contract, or protocol — it is a format, and any name system can use it.

## Abstraction

The Proquint core is **bytes4-land** and stores no node data. Node compatibility is optional and
sits behind one small abstract interface:

```solidity
interface INodeSource {                    // src/INodeSource.sol
    function ownerOfNode(bytes32 node) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}
```

`UniversalResolver` consumes `INodeSource` (constructor parameter `nodeSource`), so it can be
pointed at any node-speaking source — no ENS dependency. `NodeIndex is INodeSource` is the adapter
for the bytes4-keyed core; it reads the core through the internal `IIdView` interface
(`ownerOfId`/`resolverOfId`/`isApprovedForAll`), and its two `override` functions are
`ownerOfNode`/`isApprovedForAll`:

- permissionless `index(id)` / `indexBatch(ids)` cache `namehash4(id) -> id` (idempotent, never
  invalidated);
- `ownerOfNode` / `resolverOfNode` read live from the core (`ownerOfId` / `resolverOfId`);
- `isApprovedForAll` is a pass-through;
- `getNode(id)` is pure (`namehash4`);
- indexing a name you do not own grants nothing (ownership is read live).

## Why a cache at all?

`id -> node` is deterministic (`namehash4(id)`), but `node -> id` is not invertible. Since the core
stores ids, node-speaking layers need a mapping. That mapping is exactly the adapter’s job; the core
pays nothing and the write happens only for names that need node compatibility.

## Compatibility matrix

| Consumer | Calls by | Where |
| --- | --- | --- |
| Native Proquint / dapp | `bytes4` id | core (`ownerOfId`, `resolverOfId`, …) |
| ENS JS / wallet layers | `bytes32` node | `NodeIndex` (`INodeSource`) |
| Universal resolver | `bytes32` node | injected `INodeSource` (deploy uses `NodeIndex`) |
| L2 mirror | `bytes32` node | `L2Registry` keeps its own bridge-local cache |

No ENS registry, resolver, or protocol call is made anywhere; only the `namehash` format is shared.
The node index concept is ours (introduced 2026 in the bytes4-core refactor); it is not an ENS
construct.
