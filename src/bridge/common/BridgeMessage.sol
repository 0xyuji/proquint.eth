// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title BridgeMessage
 * @notice Wire format for L1→L2 bridge payloads.
 * @dev `abi.encode(op, ...)`. The first word is the operation code so new operations can be
 *      added without changing the transport or receiver entry points.
 */
library BridgeMessage {
    uint8 internal constant OP_SET_OWNER = 0;

    /// @notice Encode a `setOwner(id, to)` operation.
    function encodeSetOwner(bytes4 id, address to) internal pure returns (bytes memory) {
        return abi.encode(OP_SET_OWNER, id, to);
    }

    /// @notice Decode any payload into its operation and arguments.
    function decode(bytes calldata payload) internal pure returns (uint8 op, bytes4 id, address to) {
        (op, id, to) = abi.decode(payload, (uint8, bytes4, address));
    }
}
