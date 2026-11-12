// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {IBridgeAdapter} from "../common/IBridgeAdapter.sol";
import {IL1CrossDomainMessenger} from "../common/OPStackInterfaces.sol";

/**
 * @title OPStackAdapter
 * @notice `IBridgeAdapter` for OP Stack L2s (Optimism, Base, Zora, Mode, ...).
 * @dev One instance per L2 because each chain has its own canonical `L1CrossDomainMessenger`.
 *      `extra` is the `minGasLimit` for the L2 execution of the message.
 *
 *      Only the configured `manager` may call `send`, so the L2 trust anchor (the adapter is the
 *      direct `sendMessage` caller, hence the reported L1 sender) cannot be reached by anyone but
 *      an authorized `BridgeManager.bridge` call.
 *
 *      The payload is framed for the receiver: `sendMessage` invokes `target` with the message as
 *      raw calldata, so it is wrapped in `L2Bridge.onL1Message(bytes)`'s selector.
 */
contract OPStackAdapter is IBridgeAdapter {
    error ZeroAddress();
    error Unauthorized();
    error GasLimitOverflow();
    error NonZeroValue();
    error NotAContract();

    /// @dev The L2 receiver entry point (`bytes4(keccak256("onL1Message(bytes)")) == 0x33402ec6`).
    bytes4 internal constant ON_L1_MESSAGE_SELECTOR = bytes4(keccak256("onL1Message(bytes)"));

    IL1CrossDomainMessenger public immutable messenger;
    address public immutable manager;

    constructor(address messenger_, address manager_) {
        require(messenger_ != address(0) && manager_ != address(0), ZeroAddress());
        require(messenger_.code.length != 0 && manager_.code.length != 0, NotAContract());
        messenger = IL1CrossDomainMessenger(messenger_);
        manager = manager_;
    }

    /// @inheritdoc IBridgeAdapter
    function send(uint256, address target, uint256 extra, bytes calldata payload) external payable {
        require(msg.sender == manager, Unauthorized());
        // `L2Bridge.onL1Message` is non-payable; OP Stack forwards msg.value to the target, so any
        // value would make the message permanently unrelayable and lock the ETH in the messenger.
        require(msg.value == 0, NonZeroValue());
        require(extra <= type(uint32).max, GasLimitOverflow());
        // forge-lint: disable-next-line(unsafe-typecast)
        uint32 minGasLimit = uint32(extra);
        messenger.sendMessage{value: msg.value}(
            target, abi.encodeWithSelector(ON_L1_MESSAGE_SELECTOR, payload), minGasLimit
        );
    }

    /// @inheritdoc IBridgeAdapter
    function quote(uint256, address, uint256, bytes calldata) external pure returns (uint256) {
        return 0;
    }
}
