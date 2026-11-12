// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Config} from "src/Config.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {StakeVault} from "src/stake/StakeVault.sol";
import {ILido} from "src/stake/StakeVault.sol";

/**
 * @title StakeForkTest
 * @notice Fork test against the real Lido stETH: validates the shares-as-primary-balance
 *         assumption (submit returns shares, valueOf tracks the real share rate), the
 *         deposit → renew-draw → treasury path, and full-value withdrawal rounding.
 * @dev Skipped unless `L1_RPC_URL` (ethereum mainnet) is set — see `.env.example`.
 */
contract StakeForkTest is Test {
    /// @dev Lido stETH on ethereum mainnet.
    address internal constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address internal constant TREASURY = address(0x7E45);

    uint256 internal forkId;
    bool internal configured;

    Proquint internal proquint;
    Registrar internal registrar;
    StakeVault internal vault;

    address internal alice = address(0xA11CE);
    bytes4 internal constant TEST_ID = bytes4(0x00010002);
    bytes27 internal constant TEST_SECRET = bytes27(uint216(42));

    function setUp() public {
        string memory l1 = vm.envOr("L1_RPC_URL", string(""));
        configured = bytes(l1).length != 0;
        if (!configured) return;

        forkId = vm.createFork(l1);
        vm.selectFork(forkId);

        proquint = new Proquint(address(this));
        registrar = Registrar(address(proquint));
        vault = new StakeVault(STETH, address(proquint), TREASURY);
        proquint.setStakeVault(address(vault));

        vm.deal(alice, 10 ether);
    }

    function _register() internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = bytes32(abi.encodePacked(uint8(1), ID, TEST_SECRET));
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: 1e12}(commitment);
        vm.warp(block.timestamp + 26);
        vm.prank(alice);
        registrar.register{value: 0.050365 ether}(input);
        return uint256(uint32(ID));
    }

    function test_fork_deposit_tracksRealShareRate() public {
        if (!configured) return;
        _register();

        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        // stETH is ~1:1 (share rate > 1, never below), so value is within a tiny tolerance.
        assertApproxEqRel(vault.valueOf(TEST_ID), 0.02 ether, 1e15, "value ~= deposit");
        uint256 shares = vault.sharesOf(uint256(uint32(TEST_ID)));
        assertEq(ILido(STETH).getPooledEthByShares(shares), vault.valueOf(TEST_ID), "shares view");
    }

    function test_fork_renew_drawsRealStETH() public {
        if (!configured) return;
        uint256 tokenId = _register();
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        uint64 exp = proquint.expiry(tokenId);
        uint256 remaining = uint256(exp) - block.timestamp;
        uint256 floored = remaining / 365 days;
        uint256 price = ((uint256(1) << (floored + 1)) - (uint256(1) << floored)) * 0.000365 ether;

        uint256 treasuryBefore = ILido(STETH).balanceOf(TREASURY);
        vm.prank(alice);
        registrar.renew(bytes5((uint40(uint8(1)) << 32) | uint40(uint32(TEST_ID))));

        assertGt(proquint.expiry(tokenId), exp, "renewed");
        assertApproxEqRel(ILido(STETH).balanceOf(TREASURY) - treasuryBefore, price, 1e15, "treasury paid");
        assertLt(vault.valueOf(TEST_ID), 0.02 ether, "stake drawn");
    }

    function test_fork_fullValueWithdraw_roundsSafely() public {
        if (!configured) return;
        _register();
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        uint256 value = vault.valueOf(TEST_ID);
        vm.prank(alice);
        vault.withdraw(TEST_ID, value);
        assertEq(vault.valueOf(TEST_ID), 0, "fully withdrawn");
        assertGt(ILido(STETH).balanceOf(alice), 0, "stETH received");
    }
}
