# Bridge

L1 is the source of truth. The L2 copy is a **resolution mirror** only: it lets names resolve
cheaply on an L2. Bridging never transfers, locks, or mutates the L1 record.

```
src/bridge/
  common/            shared, transport-agnostic
    BridgeMessage.sol        wire format: abi.encode(uint8 op, bytes4 id, address to)
    IBridgeAdapter.sol       L1 send/quote interface
    IMessenger.sol           minimal generic L1→L2 messenger
    OPStackInterfaces.sol    L1/L2 cross-domain messenger + IProquintOwner
  l1/
    BridgeManager.sol        routing table (chainId → adapter/target/extra), authorization
    OPStackAdapter.sol       IBridgeAdapter over L1CrossDomainMessenger
    GenericMessengerAdapter.sol IBridgeAdapter over IMessenger
  l2/
    L2Bridge.sol             authenticates the L1 sender, applies the message
    L2Registry.sol           minimal `id → owner` mirror
```

## What L1 sends

`BridgeManager.bridge(id, chainId, to)`:

1. Requires `msg.sender` to be the L1 owner of `id` (via `registry.ownerOfId(id)`) or the manager owner.
2. Looks up the chain route `{adapter, target, extra}`.
3. Builds `payload = BridgeMessage.encodeSetOwner(id, to)` =
   `abi.encode(uint8 op=0, bytes4 id, address to)`.
4. Calls `adapter.send{value: msg.value}(chainId, target, extra, payload)`.

`BridgeManager.quoteBridge(id, chainId, to)` returns `IBridgeAdapter(adapter).quote(...)` for the route.
Both current adapters return `0`: OP Stack quotes `0` and generic transports price off-chain.

Only the transport framing differs per adapter:

| Adapter | Transport call | `extra` |
| --- | --- | --- |
| `OPStackAdapter` | `L1CrossDomainMessenger.sendMessage(target, abi.encodeWithSelector(onL1Message(bytes), payload), minGasLimit)` | `minGasLimit` |
| `GenericMessengerAdapter` | `IMessenger.sendMessage(destChainId, target, payload)` | unused |

`BridgeManager.bridge` remains `payable`, but the OP route requires `msg.value == 0`
(`NonZeroValue`): `L2Bridge.onL1Message` is non-payable and OP Stack forwards value to the target, so
any value would make the message unrelayable and strand ETH in the messenger. The generic messenger
keeps the documented transport-fee path and forwards `msg.value`.

The manager never mutates the L1 record.

## How L2 handles it

`L2Bridge` has two authenticated entry points:

- `onL1Message(payload)` — OP Stack. Non-payable, which is why the L1 adapter rejects value.
  Requires `msg.sender == l2Messenger` and
  `IL2CrossDomainMessenger(l2Messenger).xDomainMessageSender() == l1Sender`.
- `onBridgeMessage(srcChainId, srcSender, payload)` — generic messengers. Requires
  `msg.sender == l2Messenger`, `srcChainId == l1ChainId`, and `srcSender == l1Sender`.

Both then:

1. Decode `BridgeMessage` → `(op, id, to)`.
2. Require `op == OP_SET_OWNER` (`BadOp` otherwise).
3. Call `L2Registry.setOwner(id, to)` (bridge-gated).

## Invariants

- **One-way only: L1 → L2.** There is no L2 → L1 path, by design. L1 ownership is
  authoritative; the L2 mirror can be re-synced from L1 at any time but can never write back.
- `L2Registry.setOwner` is callable only by the configured `L2Bridge`.
- `L2Bridge` only accepts messages from the configured L2 messenger reporting the configured
  L1 sender, so a forged direct call cannot mutate the mirror.

## Notes

- **Freeze-on-bridge.** Bridging mirrors ownership but does not lock the L1 NFT. A bridged name
  remains usable on L1; the L2 entry is a convenience mirror for L2 resolution.
- **Replay.** The payload carries no nonce/timestamp. `setOwner` is idempotent, so replay is
  harmless for the current op set; a future stateful op would need a nonce.
- **Known gaps.** `L2Registry.setOwner` rejects both reserved IDs (`0x00000000`, `0xffffffff`) and
  requires `to != 0`, so a mirror entry can never be reset to "unowned" — by design, push-only.
  There is no L2 → L1 path and no lifecycle (lapse/reclaim while relaying) fork coverage yet (Q7).
