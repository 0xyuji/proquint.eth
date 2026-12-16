# Bridge — deferred one-way L1→L2 mirror experiment

Not core scope; no bridge policy or authority model selected. L1 is authoritative; L2 is a
resolution mirror only. No L2→L1 path and no payload nonce/ordering.

- `BridgeManager` (L1): routes `chainId → {adapter,target,extra}`; admin `setChain`/`removeChain`/
  `transferOwnership`; `bridge` auth = manager owner or L1 live owner; canonicalizes ID; emits
  `Bridged`; adapter must be a contract; `quoteBridge` encodes same payload.
- Adapters: `OPStackAdapter` (manager-only, `onL1Message(bytes)` framing, requires msg.value 0,
  uint32 minGasLimit) and `GenericMessengerAdapter` (manager-only, forwards value via `IMessenger`).
- `L2Bridge`: authenticator for OP messenger / generic `(srcChainId, srcSender)`; applies only
  `SET_OWNER`; canonicalizes ID; owner setters validate non-zero/contract where applicable.
- `L2Registry`: bridge-only `setOwner`; rejects zero owner and all twin IDs (incl. tombstones);
  stores owner + local `node → id` cache.

Known gaps: stale/out-of-order messages can overwrite newer mirror state; manager owner can bridge
any ID; mirror cannot reset to unowned; L2 state has no expiry. Future research should choose the
authority model first and consider nonces/epoch/state proofs or offchain reads; replay/reorg tests
required before any deployment claim.
