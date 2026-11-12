// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {IBridgeAdapter} from "../common/IBridgeAdapter.sol";
import {IMessenger} from "../common/IMessenger.sol";

/**
 * @title GenericMessengerAdapter
 * @notice `IBridgeAdapter` for any transport exposing the `IMessenger` interface.
 * @dev `extra` is unused; `msg.value` is forwarded as the transport fee. `quote` is 0
 *      because generic transports price off-chain. Only the configured `manager` may call `send`,
 *      so the L2 trust anchor (the adapter is the reported L1 sender) is gated behind an
 *      authorized `BridgeManager.bridge` call.
 */
contract GenericMessengerAdapter is IBridgeAdapter {
    error ZeroAddress();
    error Unauthorized();
    error NotAContract();

    IMessenger public immutable messenger;
    address public immutable manager;

    constructor(address messenger_, address manager_) {
        require(messenger_ != address(0) && manager_ != address(0), ZeroAddress());
        require(messenger_.code.length != 0 && manager_.code.length != 0, NotAContract());
        messenger = IMessenger(messenger_);
        manager = manager_;
    }

    /// @inheritdoc IBridgeAdapter
    function send(uint256 destChainId, address target, uint256, bytes calldata payload) external payable {
        require(msg.sender == manager, Unauthorized());
        messenger.sendMessage{value: msg.value}(destChainId, target, payload);
    }

    /// @inheritdoc IBridgeAdapter
    function quote(uint256, address, uint256, bytes calldata) external pure returns (uint256) {
        return 0;
    }
}
