// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Config} from "src/Config.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {StakeVault} from "src/stake/StakeVault.sol";
import {IStakeVault} from "src/stake/IStakeVault.sol";

/// @dev Share-based stETH stand-in: 1:1 at genesis, yield raises `pooledEth` (rate rises).
contract MockStETH {
    mapping(address => uint256) public sharesOf;
    /// @dev Allowances are nominated in tokens (ETH), matching Lido's `transferSharesFrom`.
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalShares;
    uint256 public pooledEth;
    bool public paused;

    function setPaused(bool p) external {
        paused = p;
    }

    function submit(address) external payable returns (uint256 shares) {
        require(!paused, "stopped");
        shares = totalShares == 0 ? msg.value : (msg.value * totalShares) / pooledEth;
        sharesOf[msg.sender] += shares;
        totalShares += shares;
        pooledEth += msg.value;
    }

    function getPooledEthByShares(uint256 shares) public view returns (uint256) {
        return totalShares == 0 ? shares : (shares * pooledEth) / totalShares;
    }

    function getSharesByPooledEth(uint256 eth) public view returns (uint256) {
        // Lido floors this conversion.
        return totalShares == 0 ? eth : (eth * totalShares) / pooledEth;
    }

    function balanceOf(address who) external view returns (uint256) {
        return getPooledEthByShares(sharesOf[who]);
    }

    function transferShares(address to, uint256 shares) external returns (uint256) {
        require(!paused, "stopped");
        sharesOf[msg.sender] -= shares;
        sharesOf[to] += shares;
    }

    function transferSharesFrom(address from, address to, uint256 shares) external returns (uint256) {
        require(!paused, "stopped");
        uint256 tokens = getPooledEthByShares(shares);
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= tokens, "allowance");
        if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - tokens;
        sharesOf[from] -= shares;
        sharesOf[to] += shares;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    /// @dev Simulate a positive rebase (pooled ETH grows, share count unchanged).
    function addYield(uint256 eth) external {
        pooledEth += eth;
    }
}

/// @dev Vault that always reverts, to prove the hooks are failure-contained.
contract RevertingVault {
    address public immutable proquint;

    constructor(address proquint_) {
        proquint = proquint_;
    }

    function totalSharesHeld() external pure returns (uint256) {
        return 0;
    }

    function claim(bytes4) external pure {
        revert("nope");
    }

    function payRenewal(bytes4, uint256) external pure returns (uint256) {
        revert("nope");
    }
}

abstract contract StakeBaseTest is Test {
    Proquint public proquint;
    Registrar public registrar;
    MockStETH public steth;
    StakeVault public vault;

    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public treasury = makeAddr("treasury");

    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));

    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 constant COMMIT_FEE = 1e12;
    uint256 constant PRICE_PER_YEAR = 0.000365 ether;
    uint64 constant GRACE_PERIOD = 300 days;
    uint64 constant PREMIUM_PERIOD = 65 days;
    uint256 constant REGISTRATION_PERIOD = 365 days;

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        proquint = new Proquint(deployer);
        registrar = Registrar(address(proquint));
        steth = new MockStETH();
        vault = new StakeVault(address(steth), address(proquint), treasury);
        vm.prank(deployer);
        proquint.setStakeVault(address(vault));

        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
    }

    /* ── Helpers ───────────────────────────────────────────────────── */

    function _register(address user, bytes4 id, bytes27 secret) internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = bytes32(abi.encodePacked(uint8(1), ID, secret));
        bytes32 commitment = registrar.makeCommitment(ID, secret, user);
        vm.prank(user);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(user);
        registrar.register{value: PRICE_PER_YEAR + 0.05 ether}(input);
        return uint256(uint32(ID));
    }

    function _renewInput(bytes4 id) internal pure returns (bytes5) {
        return _renewInputYears(id, 1);
    }

    function _renewInputYears(bytes4 id, uint8 yrs) internal pure returns (bytes5) {
        return bytes5((uint40(yrs) << 32) | uint40(uint32(id)));
    }

    function _renewPrice(bytes4 id, uint256 remaining) internal view returns (uint256) {
        uint256 floored = remaining / REGISTRATION_PERIOD;
        uint256 v = ((uint256(1) << (floored + 1)) - (uint256(1) << floored)) * PRICE_PER_YEAR;
        return LibProquint.isTwin(id) ? v * 5 : v;
    }

}
