# Node format — `INodeSource` / `NodeIndex`

A node is the ERC-137 namehash `bytes32` (`keccak256(parent || keccak256(label))`), used as a
lookup key/format; no ENS protocol call is made.

- Core is `bytes4`-keyed and stores no nodes.
- `INodeSource` exposes `ownerOfNode(bytes32)` and `isApprovedForAll(address,address)`.
- `NodeIndex` is the optional adapter: permissionless `index(id)`/`indexBatch(ids)` cache
  `namehash4(id) → bytes4 id`; `ownerOfNode`/`resolverOfNode` read live from the core;
  `isApprovedForAll` passes through; `getNode` is pure. `bytes4(0)` is the unindexed sentinel
  (ID 0 is an unregisterable twin tombstone).

Consumers: core/dapp use `bytes4` IDs; wallet/ENS-JS layers and `UniversalResolver` use `bytes32`
nodes via `NodeIndex`; `L2Registry` keeps its own local node cache.
