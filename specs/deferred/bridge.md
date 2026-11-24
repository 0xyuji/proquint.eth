# Spec — Bridge (`src/bridge/`)

**Scope status: deferred composition experiment.** The contracts below prove one L1-authoritative,
one-way mirror shape. They do not select the namespace's Ethereum/L2 authority model and are not a
core deployment requirement or freeze gate. Future bridge work must first choose between an
Ethereum-authoritative mirror, independent per-chain namespaces, and an application-selected
canonical deployment. See [`scope.md`](../scope.md).

One-way **L1 → L2** ownership mirror. L1 is the source of truth; the L2 entry is a resolution
mirror only. Bridging never transfers, locks, or mutates the L1 record. There is no L2 → L1 path.

```
common/
  BridgeMessage.sol          wire format: abi.encode(uint8 op, bytes4 id, address to)
  IBridgeAdapter.sol         L1 send/quote interface
  IMessenger.sol             minimal generic L1→L2 messenger
  OPStackInterfaces.sol      L1/L2 cross-domain messenger + IProquintOwner
l1/
  BridgeManager.sol          routing table (chainId → adapter/target/extra), authorization
  OPStackAdapter.sol         IBridgeAdapter over L1CrossDomainMessenger
  GenericMessengerAdapter.sol IBridgeAdapter over IMessenger
l2/
  L2Bridge.sol               authenticates the L1 sender, applies the message
  L2Registry.sol             minimal `id → owner` mirror
```

## `BridgeMessage`

`OP_SET_OWNER = 0`; `encodeSetOwner(id, to) = abi.encode(uint8 op, bytes4 id, address to)`;
`decode(payload) → (op, id, to)`. The op byte is the first word so new ops can be added without
changing the transport or receiver entry points.

## `BridgeManager` (L1)

- Immutable `registry` (implements `ownerOfId`), mutable `owner`.
- `chains[chainId] = { adapter, target, extra }`; `setChain`/`removeChain` are `onlyOwner`.
- `bridge(id, chainId, to)` `payable` — require `to != 0`, a configured route (`UnknownChain`), and
  `msg.sender == owner || msg.sender == registry.ownerOfId(id)` (`Unauthorized`); call
  `adapter.send{value: msg.value}(chainId, target, extra, BridgeMessage.encodeSetOwner(id, to))`;
  emit `Bridged`. The manager stays payable for transports that charge a fee, but the OP route
  rejects any value (see below).
- `quoteBridge(id, chainId, to)` — `IBridgeAdapter(adapter).quote(chainId, target, extra,
  BridgeMessage.encodeSetOwner(id, to))`. `to` is passed through so a payload-sensitive adapter
  quotes the exact message `bridge` would send.

`registry.ownerOfId(id)` returns `0` once a name expires, so during grace/premium only the manager
owner can bridge it.

## Adapters (`IBridgeAdapter`)

`send(chainId, target, extra, payload)` `payable` and `quote(...) → uint256`. Each adapter stores an
immutable `manager` and requires `msg.sender == manager` in `send`, so the L2 trust anchor (the
adapter is the direct `sendMessage` caller, hence the reported L1 sender) is reachable only through
an authorized `BridgeManager.bridge` call.

| Adapter | Transport | `extra` |
| --- | --- | --- |
| `OPStackAdapter` | `L1CrossDomainMessenger.sendMessage(target, abi.encodeWithSelector(onL1Message(bytes), payload), minGasLimit)` | `minGasLimit` (`uint32`) |
| `GenericMessengerAdapter` | `IMessenger.sendMessage(destChainId, target, payload)` | unused |

Both `quote` return `0`.

`OPStackAdapter` frames the payload in the L2 receiver entry point
(`abi.encodeWithSelector(bytes4(keccak256("onL1Message(bytes)")), payload)`) because OP Stack's
`relayMessage` invokes `target` with the message as raw calldata. It also requires
`msg.value == 0` (`NonZeroValue`): `L2Bridge.onL1Message` is non-payable, and OP Stack forwards value
to the target, so value would make the message unrelayable and strand ETH in the messenger.
`GenericMessengerAdapter` keeps the documented transport-fee path and forwards `msg.value`.

## `L2Bridge`

- `onL1Message(payload)` — OP Stack, **non-payable** (the L1 adapter rejects value): require
  `msg.sender == l2Messenger` and
  `IL2CrossDomainMessenger(l2Messenger).xDomainMessageSender() == l1Sender`.
- `onBridgeMessage(srcChainId, srcSender, payload)` — generic: require `msg.sender == l2Messenger`,
  `srcChainId == l1ChainId`, and `srcSender == l1Sender`.
- `_apply(payload)` — decode, require `op == OP_SET_OWNER` (`BadOp`), call
  `L2Registry.setOwner(id, to)`, emit `MessageApplied`.
- Owner admin: `setMessenger`, `setL1Sender`, `setL1ChainId`, `transferOwnership` each emit an
  update event (`MessengerUpdated`/`L1SenderUpdated`/`L1ChainIdUpdated`/`OwnershipTransferred`);
  `setRegistry` emits no event.

## `L2Registry`

Minimal mirror: `admin`, `bridge`, `_owners[id]`, `_idsByNode[node]`.
`setOwner(id, to)` is `onlyBridge`, requires `to != 0` (`ZeroAddress`) and, after normalizing, an id
outside the L1 reserved tombstones — `id != 0 && id != 0xffffffff` (`InvalidId`); stores the owner
and the namehash index, emits `OwnerSet`. `ownerOfId` normalizes; `ownerOfNode` returns `0`
for `id == 0` or a namehash mismatch. `getNode(id)` returns the namehash.

## L2 node cache

Decision: `L2Registry` keeps its own `namehash4(id) -> id` cache (`_idsByNode`) because it is
bridge-local and answers L2 node reads without an extra contract. This is not core state and does
not contradict the bytes4-only core; the bridge can adopt the `NodeIndex` shape later if needed.

## Invariants

- One-way only; `L2Registry.setOwner` is callable only by the configured `L2Bridge`.
- `L2Bridge` accepts messages only from the configured messenger reporting the configured L1
  sender, and the adapter that is that L1 sender is callable only by the `BridgeManager`.
- The payload carries no nonce/timestamp. Repeating the *latest* `setOwner` is idempotent, but a
  delayed or replayed **older** message can overwrite a newer owner. There is no ordering or
  finality guarantee here; this is an experimental mirror, not a safe cross-chain authority
  design.

## Known gaps

- `L2Registry.setOwner` rejects both reserved tombstones (`id != 0 && id != 0xffffffff`);
  because `to != 0` too, a mirror entry can never be reset to "unowned" — by design, push-only
  (see `tasks.md` P1 L2Registry item).
- `test/Bridge.t.sol` (18 tests) exercises the L2 logic directly (`onL1Message`/`onBridgeMessage`
  via mocks) plus adapter framing/auth and the OP value guard;
  `test/fork/BridgeFork.t.sol` (9 tests) covers the real OP Stack transport on mainnet forks
  (skipped unless `L1_RPC_URL`/`L2_RPC_URL` are set — see `.env.example`).
