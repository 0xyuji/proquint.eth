// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/// @notice Minimal surface the core uses to talk to the optional stake module.
/// @dev `address(0)` on `Config.stakeVault` disables every hook. `claim` is the only release
///      primitive: it pays the party entitled to the ID's stake (pending release, else record
///      owner, else the last owner) and never reverts on a failed transfer.
interface IStakeVault {
    /// @notice Deposit `msg.value` into `id`'s stake (live record owner only).
    function deposit(bytes4 id) external payable;
    /// @notice Deposit existing stETH worth `amountInEth` (Lido allowance is in tokens).
    function depositStEth(bytes4 id, uint256 amountInEth) external;
    /// @notice Withdraw stETH worth `amountInEth` to the entitled party (full value = full exit).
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
    /// @notice The Proquint deployment this vault is bound to.
    function proquint() external view returns (address);
    /// @notice Total shares held across all IDs (nonzero = open positions; blocks rotation).
    function totalSharesHeld() external view returns (uint256);
}
