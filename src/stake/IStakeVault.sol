// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/// @notice Minimal surface the core uses to talk to the optional stake module.
/// @dev `address(0)` on `Config.stakeVault` disables every hook. `claim` is the only release
///      primitive: it pays the party entitled to the ID's remaining stake (the live owner while
///      the record exists, else the recorded last owner).
interface IStakeVault {
    /// @notice Deposit `msg.value` into `id`'s stake (live owner only).
    function deposit(bytes4 id) external payable;
    /// @notice Withdraw stETH worth `amountInEth` from `id`'s stake (entitled party only).
    function withdraw(bytes4 id, uint256 amountInEth) external;
    /// @notice Pay up to `maxStEthIn` (ETH terms) of `id`'s stake to the treasury.
    /// @dev Callable only by the Proquint deployment; used by `renew`.
    function payRenewal(bytes4 id, uint256 maxStEthIn) external returns (uint256 paidEth);
    /// @notice ETH value of `id`'s stake (Lido share rate, rounds down).
    function valueOf(bytes4 id) external view returns (uint256);
    /// @notice Party entitled to `id`'s remaining stake.
    function entitledOf(bytes4 id) external view returns (address);
    /// @notice Release all of `id`'s stake to the entitled party.
    function claim(bytes4 id) external;
}
