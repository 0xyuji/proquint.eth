// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title IBridgeAdapter
 * @notice Generic L1→L2 message adapter. One implementation per transport:
 *         OP Stack messenger, generic messenger, or a future Arbitrum/zkSync mailbox.
 * @dev The `BridgeManager` holds the per-chain routing table and delegates the actual
 *      send to the configured adapter, so new L2 types are added without touching the manager.
 */
interface IBridgeAdapter {
    /**
     * @notice Send `payload` to `target` on `destChainId`.
     * @param destChainId Destination L2 chain id.
     * @param target      Receiver contract on the L2.
     * @param extra       Adapter-specific parameter (e.g. `minGasLimit` for OP Stack).
     * @param payload     Opaque message bytes, decoded by the L2 receiver.
     */
    function send(uint256 destChainId, address target, uint256 extra, bytes calldata payload) external payable;

    /// @notice Native-token fee required to send `payload` (0 if the transport is free).
    function quote(uint256 destChainId, address target, uint256 extra, bytes calldata payload)
        external
        view
        returns (uint256);
}
