# Spec — `Registry` (`src/Registry.sol`)

Name-domain component over shared `Config`: primary pointer, resolver pointers, lifecycle views,
`getNode`, and `defaultResolver` admin.

## Primary

| Function | Behaviour |
| --- | --- |
| `setPrimary(bytes4 id)` | normalize; require live owner (`NotOwner`/`Expired`); set `_account[msg.sender].primary = ID`; emit `PrimarySet(msg.sender, ID)` |
| `clearPrimary()` | clear primary; emit `PrimarySet(msg.sender, bytes4(0))` |
| `primaryOf(address) → bytes4` | stored canonical primary ID (`0x00000000` = none) |

## Resolvers

- `setDefaultResolver(address)` — `onlyOwner`, non-zero, emits `DefaultResolverUpdated`.
- `setResolverForId(bytes4 id, address)` — normalize; require owner and live expiry; writes
  `_resolverOf[ID]` (`0` resets to current `defaultResolver`).
- Raw pointer is lazy: fresh mints write nothing; burn/reclaim delete it; transfers keep it.

## Views

| Function | Behaviour |
| --- | --- |
| `expiry(bytes4) → uint64` | effective deadline: raw expiry until `now >= expiry + PREMIUM_END`, then `0` |
| `ownerOfId(bytes4) → address` | owner while `expiry > now`, else `0` |
| `recordExists(bytes4) → bool` | `expiry > now && owner != 0` |
| `resolverOfId(bytes4) → address` | `0` if no owner, else `_resolverOf[ID]` or live `defaultResolver` |
| `available(bytes4) → bool` | `!isTwin(ID) && (expiry == 0 || now >= expiry + PREMIUM_END)` |
| `phase(bytes4) → Phase` | `Free, Active, Grace, Premium, Reserved, BurnWait` |
| `getNode(bytes4) → bytes32` | pure `LibProquint.namehash4(id)` |

`Phase` boundaries: twins (and max-expiry tombstones) are `Reserved`; `Free` is fresh or at/past
`expiry + PREMIUM_END`; `BurnWait` is an unowned burned record through `expiry + GRACE_PERIOD`;
`Premium` is the half-open `(expiry + GRACE, expiry + PREMIUM_END)`; `Grace` includes exact
`expiry`; otherwise `Active`.

## Node adapter

Core stores no node state. `NodeIndex` separately caches `namehash4(id) → bytes4 id` via
permissionless `index`/`indexBatch` and serves `ownerOfNode`/`resolverOfNode`/
`isApprovedForAll`. `bytes4(0)` is an unindexed sentinel (ID 0 is an unregisterable twin).
