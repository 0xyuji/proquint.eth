# Spec — `UniversalResolver` (`src/Resolver.sol`)

Standalone, registry-agnostic storage resolver. Works with **any** bytes32 namehash (ENS/.eth,
Proquint, .wei, .gwei, …). Owner-scoped storage: `node → live owner → key → bytes`,
where keys are `keccak256(getter calldata)`. Supports delegation to other on-chain resolvers, ENSIP-10
`resolve(bytes,bytes)`, ENSIP-23 `multicall`, and a fallback for getter-style calls. This is
**format compatibility only** — the resolver works for any bytes32 namehash and does not interact
with the ENS protocol.

## State

| Slot | Type | Meaning |
| --- | --- | --- |
| `nodeSource` | `INodeSource` (immutable) | abstract ERC-137 node source (usually `NodeIndex`, or any contract exposing `ownerOfNode` / `isApprovedForAll`); node lookups are not on the core |
| `_records` | `mapping(bytes32 => mapping(address => mapping(bytes32 => bytes)))` | node + current owner + key → value; `records(node,key)` returns the current owner's raw value (or empty when unowned) |
| `approval` | `mapping(address => mapping(bytes32 => mapping(address => bool)))` | owner-scoped per-node operator approvals |
| `delegates` | `mapping(bytes32 => address)` | per-node delegate resolver |
| `delegateSetBy` | `mapping(bytes32 => address)` | the owner that set `delegates[node]` |

## Authorization

`_checkAuth(node, operator)`:
1. `o = nodeSource.ownerOfNode(node)`; if `o == 0` → false.
2. `operator == o` or `approval[o][node][operator]` → true.
3. `nodeSource.isApprovedForAll(o, operator)` → true.
4. `operator == _contractOwner(o)` (EIP-173 owner of a contract/7702 account) → true.

`_contractOwner` inspects `extcodesize` and rejects 7702-delegated EOAs before calling `owner()`.

## Write API

| Function | Behaviour |
| --- | --- |
| `write(node, key, data)` | `_authorized(node)` (`Unauthorized`); overwrite; emit `RecordUpdated` |
| `writeBatch(node, keys[], datas[])` | `_authorized`; `keys.length == datas.length` (`LengthMismatch`); loop write |
| `deleteRecord(node, key)` | `_authorized`; delete; emit |
| `deleteBatch(node, keys[])` | `_authorized`; loop delete |

## Read API

| Function | Behaviour |
| --- | --- |
| `records(node, key)` | raw storage accessor |
| `readBatch(node, keys[]) → bytes[]` | if a delegate is set, forward; else `_getLocal` per key |
| `resolve(name, request) → bytes` | ENSIP-10: `multicall(bytes[])` branch, else decode `node` from `request[4:36]`, forward to delegate or `_getLocal` |
| `multicall(data[]) → bytes[]` | `_batchRead` |
| `fallback(bytes) → bytes` | getter-style call: require `request.length > 35`, decode node, delegate or `_getLocal`, return raw |
| `supportsInterface(bytes4)` | `0x01ffc9a7` (ERC-165), `0x9061b923` (ENSIP-10) |

`_getLocal(node, key)` returns the stored value, decompressing when the first 4 bytes are
`cdDecompress(bytes)` or `flzDecompress(bytes)`. Decompression runs through the external
`decompress(bytes4, bytes)` self-call inside a `try/catch`; a malformed payload falls back to the
raw stored bytes instead of reverting the read.

## Delegation

- `setDelegate(node, delegate)` — authorized by the current node owner (or its EIP-173 owner);
  rejects `delegate == address(this)` and any non-zero delegate without code (EOA), both
  `InvalidDelegate`, so a node cannot self-delegate/recurse and an EOA cannot shadow local records
  with empty answers; `address(0)` is allowed to clear. Records `delegateSetBy[node] = owner`; emits
  `DelegateSet`.
- `approve(node, operator, approved)` — authorized by the current node owner; emit `Approval`.
- `isApproved(node, operator) → bool`.

Single delegation forwards the original ENSIP-10 getter calldata; batch delegation uses the custom
wire format `resolve("", abi.encode(node, keys))` returning `bytes[]`. A delegate must implement
both to serve both paths.

A delegate is served only while its setter is still the node's owner: every read path resolves the
delegate through `_activeDelegate(node)`, which returns `0` once
`delegateSetBy[node] != _nodeOwner(node)`. A previous owner's delegate therefore cannot hijack the
next owner's reads, and a name that lapses into grace/premium (owner `0`) serves local records
instead of the stale delegate. The stored pointer is retained (not deleted) so the owner can still
clear it with `setDelegate(node, 0)`.

## Invariants / known gaps

- `approval` is **owner-scoped** (`approval[o][node][operator]`), so a transfer silently drops it.
- `delegateSetBy` makes a delegate owner-address-scoped, not ownership-epoch-scoped: if the
  same address reacquires a name after another owner, its old delegate can become active again.
  The same applies to `approval[owner][node][operator]` on reacquisition.
- Records under a different owner's address remain stored but are not served to the
  current owner. Reacquisition by the **same address** reactivates that address's old
  records; address-scoping is not a transfer-epoch mechanism.
- `readBatch` decodes a delegate's `bytes[]` via an external self-call (`decodeBatch`) so a
  malformed ≥64-byte return is caught rather than reverting the batch, and it only accepts a
  decoded array whose length matches `keys.length`.

## Approval hygiene

Decision: per-node approvals are **owner-scoped** (`approval[currentOwner][node][operator]`), so a
transfer or re-registration to a different owner makes a previous owner's approval inert without
a clearing write. If the previous address later reacquires the name, its approvals become active
again; an owner should explicitly revoke approvals it no longer wants. No transfer hook is added
to purge stale storage: it would couple the core to the resolver.

## Records across re-registration

Decision: records are keyed by `node`, **current live owner address**, and key.
A transfer or re-registration to a different address reads blank records and
does not delete any past owner's storage. The same address reacquiring the node
sees its old records again, just as old approvals and delegates can reactivate.
Guaranteeing a blank slate on **every** transfer, even Alice → Bob → Alice,
would require an ownership epoch / transfer-hook design that the bytes4 core
does not expose; do not claim owner hashing supplies that guarantee.

## Integration

- Constructed with a node source, not the core: deploy wires
  `new UniversalResolver(address(new NodeIndex(address(proquint))))`, and the resolver stores that as
  `nodeSource`. It is called by `Proquint`'s `defaultResolver` / per-token `_resolverOf` pointers.
- Node-source-agnostic: the same deployment serves any namehash-based naming system; `node` is a
  format, not an ENS protocol integration.
