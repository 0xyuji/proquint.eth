# Spec — `Registry` (`src/Registry.sol`)

Abstract name domain: the primary (reverse-registrar) pointer, resolver pointers, bytes4-keyed
views, the pure `getNode` convenience, and the `defaultResolver` admin. Inherits `Config`;
reads/writes shared state directly. Registration/renewal business lives in `Registrar`; transfers
in `ERC721`. Node lookups (`ownerOfNode`/`resolverOfNode`) live in the optional `NodeIndex`
adapter, not here.

## Primary (reverse registrar)

| Function | Behaviour |
| --- | --- |
| `setPrimary(bytes4 id)` | normalize; require `_token[tokenId].owner == msg.sender` (`NotOwner`) and `_token[tokenId].expiry > now` (`Expired`); set `_account[msg.sender].primary = tokenId`; emit `PrimarySet` |
| `clearPrimary()` | delete `_account[msg.sender].primary`; emit `PrimarySet(msg.sender, 0)` |
| `primaryOf(address) → uint256` | `_account[owner].primary` (`0` = none) |

A primary token cannot be transferred (`ERC721.transferFrom` reverts `PrimaryLocked`) until the
owner switches or clears it. Setting a new primary while one exists simply replaces the pointer
(the old token becomes reserve).

## Reserve acceptance

| Function | Behaviour |
| --- | --- |
| `setAcceptsReserves(bool)` | set `_account[msg.sender].accepts`; emit `ReserveAcceptanceSet` |
| `acceptsReserves(address) → bool` | `_account[account].accepts` (default `false`) |

Default off. Both mint-to-others paths require `to == msg.sender || _account[to].accepts`
(`UnsolicitedReserve`) — `Registrar.registerReserve(input, to)` and `Registrar.registerPremium(input, to)`
— so a balance cannot be filled with unsolicited mints to exhaust the `MAX_IDS` cap, and the premium
path (which also writes `to`'s primary) cannot claim a name or a reverse record on someone else's
behalf. Minting to yourself never needs consent.

## Resolvers

| Function | Behaviour |
| --- | --- |
| `setDefaultResolver(address)` | `onlyOwner`; non-zero; emit `DefaultResolverUpdated` |
| `setResolverForId(bytes4 id, address)` | normalize → require owner + live → write `_resolverOf` |

The setter inlines the gate: `_token[tokenId].owner == msg.sender` (`Unauthorized`) **and**
`_token[tokenId].expiry > now` (`Expired`) — a stale owner cannot repoint resolution during
grace/premium. The raw pointer is lazy: a fresh mint writes nothing, `0` resolves to the **live**
`defaultResolver`, and a reclaim or either burn deletes `_resolverOf`, so a custom resolver never
survives a burn/re-registration. `resolverOfId` returns `0` when the record has no owner (burned).

## Views

| Function | Behaviour |
| --- | --- |
| `expiry(bytes4 id) → uint64` | **effective** deadline: `0` once `now >= _token[tokenId].expiry + PREMIUM_END` (never registered, burned, or FREE); otherwise the raw deadline. `>=` matches `registerPremium`'s strict `<` upper bound so there is no dead second |
| `resolverOfId(bytes4 id) → address` | `0` if unminted, else stored `_resolverOf[tokenId]` or `defaultResolver` when unset |
| `ownerOfId(bytes4 id) → address` | owner while live, `0` once `expiry <= now` (grace onward); read inline |
| `recordExists(bytes4 id) → bool` | live-owner check inline |
| `phase(bytes4 id) → Phase` | lifecycle phase (see below) |
| `available(bytes4 id) → bool` | the `register*` gate: `now >= _token[tokenId].expiry + PREMIUM_END` (tombstones read `false`) |
| `getNode(bytes4 id) → bytes32` | `LibProquint.namehash4(id)` (pure; `namehash4` normalizes internally) |

### `Phase` (quote view)

`enum Phase { Free, Active, Grace, Premium, Reserved }`, mirroring the live gates exactly:

| Phase | Condition |
| --- | --- |
| `Reserved` | raw `_token[].expiry == type(uint64).max` (`NULL_ID`/`CONTROL_ID` tombstones) |
| `Free` | `now >= expiry + PREMIUM_END` (never registered, burned, or fully lapsed) |
| `Premium` | `now > expiry + GRACE_PERIOD` (half-open, matching `registerPremium`) |
| `Grace` | `now >= expiry` |
| `Active` | `now < expiry` |

`available(id)` is the same `Free` predicate as a `bool`, so clients no longer reconstruct
lifecycle state from timestamps.

### Liveness convention

"Live" is uniformly `_token[tokenId].expiry > block.timestamp`. `ownerOfId`/`recordExists` return `0`/false
as soon as a name expires (grace onward), matching resolver-write authorization (`setResolverForId`,
`transferFrom`, `setPrimary`, `rejectReserve`). `resolverOfId` intentionally gates only
on `_token[].owner != 0`, so a lapsed-but-unburned name still reports its stored resolver (reads keep
working through grace; writes are blocked), while a burned record reads `0`. This asymmetry is a
documented read-surface choice — see `tasks.md`.

## Node lookups (adapter)

The core exposes **no** node-keyed state or views. `getNode(bytes4)` is pure convenience;
everything else is the optional `NodeIndex` adapter:

| Function | Behaviour |
| --- | --- |
| `index(bytes4)` / `indexBatch(bytes4[])` | permissionless; cache `namehash4(id) -> id` in the adapter's own mapping (idempotent) |
| `ownerOfNode(bytes32)` | adapter `idOf[node]` → core `ownerOfId` (live check unchanged) |
| `resolverOfNode(bytes32)` | adapter `idOf[node]` → core `resolverOfId` |
| `isApprovedForAll(address,address)` | passthrough to the core |

Deploy: `UniversalResolver(address(new NodeIndex(address(proquint))))`. Indexing a name you do not
own grants nothing — ownership and expiry are always read live from the core, and the deterministic
`id -> node` mapping is never invalidated.

## Internal

## Node adapter migration

`node` is only the ENS-compatible `namehash` **format** (used by ENS JS/wallet layers). Proquint is
not an ENS deployment and does not call the ENS registry; adapters convert the format only.



- **Writes are id-based**: `setResolverForId` is the only resolver setter. Integrators that used
  `setResolverForNode` must resolve the id first (their own cache, or `NodeIndex.idOf(node)`).
- **Reads** stay node-compatible through `NodeIndex` (`ownerOfNode` / `resolverOfNode`).
- **Indexing** is permissionless; the deploy/ops choice is whether to run `indexBatch` as a
  service or leave it to users. Either way the adapter entry is idempotent and grants nothing.

## Integration

- `UniversalResolver` consumes the abstract `INodeSource` (`ownerOfNode`, `isApprovedForAll`), implemented by `NodeIndex`.
- `BridgeManager` calls `ownerOfId` for bridge authorization.
- `Registrar` reads/writes `_account[].primary`, `_resolverOf`, `defaultResolver` directly (no node index).
