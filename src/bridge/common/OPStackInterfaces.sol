// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/// @notice OP Stack L1 cross-domain messenger (used by `OPStackAdapter`).
interface IL1CrossDomainMessenger {
    function sendMessage(address target, bytes calldata message, uint32 minGasLimit) external payable;
}

/// @notice OP Stack L2 cross-domain messenger (used by `L2Bridge` for sender authentication).
interface IL2CrossDomainMessenger {
    function xDomainMessageSender() external view returns (address);
}

/// @notice L1 registry view needed by `BridgeManager` for authorization.
interface IProquintOwner {
    function ownerOfId(bytes4 id) external view returns (address);
}
