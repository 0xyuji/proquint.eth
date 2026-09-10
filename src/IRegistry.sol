// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title IRegistry
 * @notice Registry-specific interface for ENS-style namehash lookups.
 */
interface IRegistry {
    /// @notice Resolve namehash to owner (address(0) if expired past grace).
    function owner(bytes32 node) external view returns (address);
}
