# Spec — UniversalResolver

Registry-agnostic storage resolver for any bytes32 namehash. Format compatibility only; no ENS
registry/protocol dependency.

## State and authorization

- `nodeSource` immutable `INodeSource` (deploy uses `NodeIndex`).
- `_records[node][owner][key]` — owner-scoped records; keys are getter-calldata hashes.
- `approval[owner][node][operator]`, `delegates[node]`, `delegateSetBy[node]`.
- `_checkAuth(node, operator)` accepts live node owner, owner-scoped approval, core
  `isApprovedForAll`, or EIP-173 contract owner of a contract account (EOA/7702 filtered).
- A delegate is active only while `delegateSetBy[node] == nodeSource.ownerOfNode(node)`.

## Surface

- Writes: `write`, `writeBatch` (length check), `deleteRecord`, `deleteBatch`.
- Reads: `records`, `readBatch` (delegate batch wire format `resolve("", abi.encode(node,keys))`
  returning `bytes[]`, guarded length decode), `resolve(name, request)` (ENSIP-10 + `multicall`),
  `multicall`, `fallback`.
- Local reads decompress `cdDecompress(bytes)`/`flzDecompress(bytes)` via caught self-call; malformed
  data falls back to raw stored bytes.
- `setDelegate(node, delegate)` rejects self and code-less delegates; `address(0)` clears.
  `approve(node, operator, bool)`; `isApproved`.
- `supportsInterface`: ERC-165 + ENSIP-10.

## Behavior notes

- Records/approvals/delegates are owner-address-scoped, not ownership-epoch-scoped: a different
  owner reads blank records; the same address reacquiring the name revives its old records,
  approvals, and delegate.
- Unauthorized writes/deletes revert `Unauthorized`; unowned nodes read empty.
