// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title IMessenger
 * @notice Minimal generic L1→L2 messenger (LayerZero/Connext/Wormhole-style).
 * @dev Adapters wrap a concrete transport in `IBridgeAdapter`.
 */
interface IMessenger {
    /// @notice Send `payload` to `target` on `destChainId`, forwarding native fee.
    function sendMessage(uint256 destChainId, address target, bytes calldata payload) external payable;
}
