# Spec — `Registry` (`src/Registry.sol`)

Abstract name domain: the primary (reverse-registrar) pointer, resolver pointers, ENS-style
namehash views, and the `defaultResolver` admin. Inherits `Config`; reads/writes shared state
directly. Registration/renewal business lives in `Registrar`; transfers in `ERC721`.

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
| `setResolverForId(bytes4 id, address)` | normalize → `_setResolver(tokenId, resolver)` |
| `setResolverForNode(bytes32 node, address)` | `_idsByNode[node]` → `_setResolver` |

`_setResolver(tokenId, newResolver)` requires `_token[tokenId].owner == msg.sender` (`Unauthorized`)
**and** `_token[tokenId].expiry > now` (`Expired`) — a stale owner cannot repoint resolution during
grace/premium. The resolver pointer defaults to `defaultResolver` (registration leaves it unset); `0` on a
burned token.

## Views

| Function | Behaviour |
| --- | --- |
| `expiry(bytes4 id) → uint64` | **effective** deadline: `0` once `now >= _token[tokenId].expiry + PREMIUM_END` (never registered, burned, or FREE); otherwise the raw deadline. `>=` matches `registerPremium`'s strict `<` upper bound so there is no dead second |
| `resolverOfId(bytes4 id) → address` | `_resolve(tokenId)` — `0` if unminted, else stored resolver or `defaultResolver` when unset |
| `resolverOfNode(bytes32 node) → address` | `_resolve(_idsByNode[node])` |
| `ownerOfId(bytes4 id) → address` | `_ownerOfLive(tokenId)` — owner while live, `0` once `expiry <= now` (grace onward) |
| `ownerOfNode(bytes32 node) → address` | `_ownerOfLive(_idsByNode[node])` |
| `recordExists(bytes4 id) → bool` | `_ownerOfLive(tokenId) != 0` |
| `phase(bytes4 id) → Phase` | lifecycle phase (see below) |
| `available(bytes4 id) → bool` | the `register*` gate: `now >= _token[tokenId].expiry + PREMIUM_END` (tombstones read `false`) |
| `getNode(bytes4 id) → bytes32` | `LibProquint.namehash4(normalize(id))` |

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

"Live" is uniformly `_token[tokenId].expiry > block.timestamp`. `owner`/`recordExists` return `0`/false
as soon as a name expires (grace onward), matching resolver-write authorization (`setResolverForId`, `setResolverForNode`,
`transferFrom`, `setPrimary`, `rejectReserve`). `resolverOfId/resolverOfNode` intentionally gates only
on `_token[].owner != 0`, so a lapsed-but-unburned name still reports its stored resolver (reads keep
working through grace; writes are blocked). This asymmetry is a documented read-surface choice —
see `tasks.md`.

## Internal

- `_ownerOfLive(tokenId)` — `_token[tokenId].expiry <= now ? 0 : _token[tokenId].owner`.
- `_resolve(tokenId)` — `_token[tokenId].owner == 0 ? 0 : (_resolverOf[tokenId] || defaultResolver)`.
- `_setResolver(tokenId, newResolver)` — owner + liveness gate.

## Integration

- `UniversalResolver` calls `ownerOfNode` and `isApprovedForAll` for write authorization.
- `BridgeManager` calls `ownerOfId` for bridge authorization.
- `Registrar` reads/writes `_primary`, `_resolverOf`, `_idsByNode`, `defaultResolver` directly.
