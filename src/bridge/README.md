# Bridge (deferred experiment)

One-way L1→L2 ownership mirror; not core state or a deployment claim. L1 remains authoritative.

- `common/`: `BridgeMessage` (`abi.encode(uint8 op, bytes4 id, address to)`), adapter/messenger
  interfaces, OP Stack interfaces.
- `l1/`: `BridgeManager` (chain routes, auth, canonical ID, quote/bridge), `OPStackAdapter`
  (`onL1Message(bytes)` framing, zero-value guard), `GenericMessengerAdapter`.
- `l2/`: `L2Bridge` (messenger/source auth, `SET_OWNER` apply), `L2Registry` (bridge-only mirror,
  rejects zero owner and twin IDs, local node cache).

Known gap: no nonce/order/finality; stale messages can overwrite newer mirror state. Tests:
`test/Bridge.t.sol` (unit) and `test/fork/BridgeFork.t.sol` (optional fork env).
