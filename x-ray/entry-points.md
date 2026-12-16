# Entry Point Map

> **Archived snapshot:** entry points here predate the current open-reserve and
> self-only premium APIs. See `src/Registrar.sol` and `specs/core/registrar.md`.

> Proquint Name System | 31 entry points | 15 permissionless | 6 role-gated | 10 admin-only

---

## Protocol Flow Paths

### Setup (Owner)

`constructor(owner_)` → `setDefaultResolver()` → system ready

### User Registration Flow

`commit(hash)` ◄── 25s–25min wait → `register(input)` → name is caller's primary
                                  ├─→ `registerReserve(input, to)` → name in `to`'s reserve
                                  │        (to != msg.sender requires to's opt-in)
                                  └─→ `registerPremium(input, to)` ◄── premium window active
                                           (to != msg.sender requires to's opt-in too;
                                            also sets to's primary)

### User Lifecycle

`[register above]` → `renew(input)` ◄── must be within grace
                   ├─→ `setPrimary(id)` ← switch active primary
                   ├─→ `clearPrimary()` → unlock for transfer
                   ├─→ `setAcceptsReserves(bool)` → opt in/out of names minted to you by others
                   ├─→ `transferFrom(from, to, id)` ◄── not primary, not expired
                   ├─→ `rejectReserve(id)` → burn an active/free reserve name (no refund)
                   └─→ `cleanReserve(id)` → anyone burns a fully-free reserve (no refund)

### Resolver Flow

`[register above]` → `setResolverForId(id, addr)` → `UniversalResolver.write(node, key, data)` → `readBatch()`

### Bridge Flow (Name Owner or Manager Owner)

`[register above]` → `BridgeManager.bridge(id, chainId, to)` → `Adapter.send()` → L1 Messenger → L2 Messenger → `L2Bridge.onL1Message()` → `L2Registry.setOwner(id, to)`

---

## Permissionless

### `Registrar.commit()`

| Aspect | Detail |
|--------|--------|
| Visibility | external nonpayable, `noBatching` |
| Caller | User |
| Parameters | `commitment` (user-controlled) |
| Call chain | → leading-zero PoW check on `keccak256(commitment, msg.sender)` |
| State modified | `commitments[commitment]` |
| Value flow | none |
| Reentrancy guard | no (tstore noBatching prevents batching only) |

### `Registrar.register()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, `noBatching` |
| Caller | User |
| Parameters | `input` bytes32 (user-controlled: yrs, id, secret packed) |
| Call chain | → `_decodeInput()` → `priceWei()` → `_consumeCommitment()` → `LibProquint.normalize()` → `_refundExcess()` |
| State modified | `_expiryOf`, `_ownerOf`, `_balanceOf`, `_primary`, `_resolverOf`, `_idsByNode`, `_totalSupply`, `_approvals` (if reclaim), `commitments` |
| Value flow | in (ETH: exponential pricing) |
| Reentrancy guard | no |

### `Registrar.registerReserve()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, `noBatching` |
| Caller | User (registers for `to`) |
| Parameters | `input` bytes32 (user-controlled), `to` address (user-controlled) |
| Call chain | → `_decodeInput()` → consent gate (`to == msg.sender \|\| _acceptsReserves[to]`) → `priceWei()` → `_consumeCommitment()` → `_refundExcess()` |
| State modified | `_expiryOf`, `_ownerOf`, `_balanceOf`, `_resolverOf`, `_idsByNode`, `_totalSupply`, `_approvals`, `commitments` |
| Value flow | in (ETH) |
| Reentrancy guard | no |

### `Registrar.registerPremium()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, `noBatching` |
| Caller | User |
| Parameters | `input` bytes32 (user-controlled), `to` address (user-controlled) |
| Call chain | → consent gate (`to == msg.sender \|\| _acceptsReserves[to]`) → `_decodeInput()` → `priceWei()` → `_consumeCommitment()` → `_refundExcess()` |
| State modified | `_expiryOf`, `_ownerOf`, `_balanceOf`, `_primary`, `_resolverOf`, `_idsByNode`, `_approvals`, `commitments` |
| Value flow | in (ETH: base + premium) |
| Reentrancy guard | no |

### `Registrar.renew()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable |
| Caller | Anyone (for any name) |
| Parameters | `input` bytes5 (user-controlled: yrs + id) |
| Call chain | → `renewPriceWei()` → `_refundExcess()` |
| State modified | `_expiryOf` |
| Value flow | in (ETH: marginal renewal price) |
| Reentrancy guard | no |

### `Registrar.rejectReserve()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Token owner |
| Parameters | `id` bytes4 (user-controlled) |
| Call chain | → `LibProquint.normalize()` |
| State modified | `_approvals`, `_expiryOf`, `_resolverOf`, `_balanceOf`, `_totalSupply`, `_ownerOf` |
| Value flow | none (burn, no refund) |
| Reentrancy guard | no |

### `Registrar.cleanReserve()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Anyone (fully-free reserves only) |
| Parameters | `id` bytes4 (user-controlled) |
| Call chain | → `LibProquint.normalize()` |
| State modified | `_approvals`, `_expiryOf`, `_resolverOf`, `_balanceOf` (of the holder), `_totalSupply`, `_ownerOf` |
| Value flow | none (burn, no refund) |
| Reentrancy guard | no — reverts `Expired` unless fully free and `PrimaryLocked` on a primary |

### `ERC721.approve()`

| Aspect | Detail |
|--------|--------|
| Visibility | public |
| Caller | Token owner or operator |
| Parameters | `to` (user-controlled), `tokenId` (user-controlled) |
| Call chain | direct storage write |
| State modified | `_approvals[tokenId]` |
| Value flow | none |
| Reentrancy guard | no |

### `ERC721.setApprovalForAll()`

| Aspect | Detail |
|--------|--------|
| Visibility | public |
| Caller | Any address |
| Parameters | `operator` (user-controlled), `approved` (user-controlled) |
| Call chain | direct storage write |
| State modified | `_operatorApprovals[msg.sender][operator]` |
| Value flow | none |
| Reentrancy guard | no |

### `ERC721.transferFrom()`

| Aspect | Detail |
|--------|--------|
| Visibility | public |
| Caller | Owner, approved, or operator |
| Parameters | `from` (user-controlled), `to` (user-controlled), `tokenId` (user-controlled) |
| Call chain | direct storage writes (inline primary lock + expiry fee) |
| State modified | `_expiryOf` (fee deducted), `_approvals`, `_balanceOf`, `_ownerOf` |
| Value flow | none (time fee deducted from expiry) |
| Reentrancy guard | no |

### `ERC721.safeTransferFrom()`

| Aspect | Detail |
|--------|--------|
| Visibility | public |
| Caller | Owner, approved, or operator |
| Parameters | `from`, `to`, `tokenId` (user-controlled), optional `data` |
| Call chain | → `transferFrom()` → `IERC721Receiver(to).onERC721Received()` |
| State modified | same as `transferFrom` |
| Value flow | none |
| Reentrancy guard | no — callback to `to` after state update |

### `Registry.setPrimary()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Token owner (msg.sender check) |
| Parameters | `id` bytes4 (user-controlled) |
| Call chain | → `LibProquint.normalize()` |
| State modified | `_primary[msg.sender]` |
| Value flow | none |
| Reentrancy guard | no |

### `Registry.clearPrimary()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Any address (clears own primary) |
| Parameters | none |
| Call chain | direct delete |
| State modified | `_primary[msg.sender]` |
| Value flow | none |
| Reentrancy guard | no |

### `Registry.setAcceptsReserves()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Any address (sets own preference) |
| Parameters | `accepts` bool (user-controlled) |
| Call chain | direct write |
| State modified | `_acceptsReserves[msg.sender]` |
| Value flow | none |
| Reentrancy guard | no — gates `Registrar.registerReserve` **and** `Registrar.registerPremium` for unsolicited mints |

### `UniversalResolver.write()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Node owner, approved operator, or contract owner |
| Parameters | `node` (user-controlled), `key` (user-controlled), `data` (user-controlled) |
| Call chain | → `_authorized()` → `_checkAuth()` → `registry.ownerOfNode(node)` |
| State modified | `records[node][key]` |
| Value flow | none |
| Reentrancy guard | no |

### `UniversalResolver.writeBatch()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Node owner, approved operator, or contract owner |
| Parameters | `node`, `keys[]`, `datas[]` (user-controlled) |
| Call chain | → `_authorized()` → `_checkAuth()` → `registry.ownerOfNode(node)` |
| State modified | `records[node][keys[i]]` for each i |
| Value flow | none |
| Reentrancy guard | no |

### `UniversalResolver.deleteRecord()` / `deleteBatch()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Node owner, approved operator, or contract owner |
| Parameters | `node`, `key(s)` (user-controlled) |
| Call chain | → `_authorized()` |
| State modified | `records[node][key]` |
| Value flow | none |
| Reentrancy guard | no |

---

## Role-Gated

### `onlyBridge` (L2Registry.bridge)

#### `L2Registry.setOwner()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, `onlyBridge` |
| Caller | L2Bridge contract |
| Parameters | `id` bytes4 (protocol-derived), `to` address (protocol-derived from L1 message) |
| Call chain | → `LibProquint.normalize()` → `LibProquint.namehash4()` |
| State modified | `_owners[id]`, `_idsByNode[node]` |
| Value flow | none |
| Reentrancy guard | no |

### `L2Bridge.onL1Message()` (msg.sender == l2Messenger)

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | L2 canonical messenger only |
| Parameters | `payload` (protocol-derived from L1) |
| Call chain | → `BridgeMessage.decode()` → `L2Registry.setOwner()` |
| State modified | L2Registry `_owners`, `_idsByNode` |
| Value flow | none |
| Reentrancy guard | no |

### `L2Bridge.onBridgeMessage()` (msg.sender == l2Messenger)

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | L2 generic messenger only |
| Parameters | `srcChainId` (protocol-derived), `srcSender` (protocol-derived), `payload` (protocol-derived) |
| Call chain | → `BridgeMessage.decode()` → `L2Registry.setOwner()` |
| State modified | L2Registry `_owners`, `_idsByNode` |
| Value flow | none |
| Reentrancy guard | no |

### `BridgeManager.bridge()` (name owner OR manager owner)

| Aspect | Detail |
|--------|--------|
| Visibility | external payable |
| Caller | L1 name owner or BridgeManager owner |
| Parameters | `id` (user-controlled), `chainId` (user-controlled), `to` (user-controlled) |
| Call chain | → `IProquintOwner(registry).ownerOfId(id)` → `IBridgeAdapter(adapter).send()` |
| State modified | none (emits event, forwards msg.value) |
| Value flow | out (msg.value forwarded as transport fee) |
| Reentrancy guard | no |

### `OPStackAdapter.send()` / `GenericMessengerAdapter.send()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable |
| Caller | BridgeManager (no modifier, but only useful via BridgeManager) |
| Parameters | `destChainId`, `target`, `extra`, `payload` (protocol-derived from BridgeManager) |
| Call chain | → `messenger.sendMessage()` |
| State modified | none |
| Value flow | out (msg.value to messenger) |
| Reentrancy guard | no |

---

## Admin-Only

| Contract | Function | Parameters | State Modified |
|----------|----------|------------|----------------|
| Config (Proquint) | `transferOwnership(newOwner)` | `newOwner` address | `_owner` |
| Registry (Proquint) | `setDefaultResolver(newResolver)` | `newResolver` address | `defaultResolver` |
| Proquint | `setTokenURI(newGenerator)` | `newGenerator` address | `tokenURIGenerator` |
| Registrar (Proquint) | `withdraw()` | none | contract ETH balance → `_owner` |
| Registry (Proquint) | `setResolverForId(id, newResolver)` | `id`, `newResolver` | `_resolverOf[tokenId]` |
| BridgeManager | `setChain(chainId, adapter, target, extra)` | chainId, adapter, target, extra | `chains[chainId]` |
| BridgeManager | `removeChain(chainId)` | chainId | `chains[chainId]` deleted |
| BridgeManager | `transferOwnership(newOwner)` | `newOwner` | `owner` |
| L2Bridge | `setMessenger(newMessenger)` | `newMessenger` | `l2Messenger` |
| L2Bridge | `setL1Sender(newSender)` | `newSender` | `l1Sender` |
| L2Bridge | `setL1ChainId(newChainId)` | `newChainId` | `l1ChainId` |
| L2Bridge | `setRegistry(newRegistry)` | `newRegistry` | `registry` |
| L2Bridge | `transferOwnership(newOwner)` | `newOwner` | `owner` |
| L2Registry | `setBridge(newBridge)` | `newBridge` | `bridge` |
| L2Registry | `transferOwnership(newOwner)` | `newOwner` | `admin` |

Note: `setResolverForId(id, addr)` on `Registry` is gated by `_ownerOf[tokenId] == msg.sender` (token-owner-gated, not admin-gated), listed here for completeness but practically permissionless to the name's owner.
