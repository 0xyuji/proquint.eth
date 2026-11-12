// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title IRegistry
 * @notice Registry read surface consumed by the universal resolver: the ENS-style namehash owner
 *         lookup plus the ERC-721 operator check used for per-node write authorization.
 */
interface IRegistry {
    /// @notice Resolve namehash to owner (address(0) once `expiry <= now`, i.e. grace onward).
    function ownerOfNode(bytes32 node) external view returns (address);

    /// @notice ERC-721 operator approval, consulted when authorizing resolver writes.
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}
