// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {StakeBaseTest, MockStETH} from "./StakeBase.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {Config} from "src/Config.sol";
import {StakeVault} from "src/stake/StakeVault.sol";

/// @notice Boundary maths for the stake/renewal/exit model.
contract StakeEdgesTest is StakeBaseTest {
    function test_stakeExactlyPrice_fullySelfRenews() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        uint64 exp = proquint.expiry(tokenId);
        uint256 price = _renewPrice(TEST_ID, uint256(exp) - block.timestamp);

        vm.prank(alice);
        vault.deposit{value: price}(TEST_ID);
        assertEq(vault.valueOf(TEST_ID), price);

        uint256 bal = alice.balance;
        vm.prank(alice);
        registrar.renew(_renewInput(TEST_ID));

        assertGt(proquint.expiry(tokenId), exp, "renewed");
        assertEq(vault.valueOf(TEST_ID), 0, "stake drained exactly");
        assertEq(alice.balance, bal, "caller paid nothing");
    }

    function test_stakePriceMinusOne_callerPaysOneWei() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        uint64 exp = proquint.expiry(tokenId);
        uint256 price = _renewPrice(TEST_ID, uint256(exp) - block.timestamp);

        vm.prank(alice);
        vault.deposit{value: price - 1}(TEST_ID);

        uint256 bal = alice.balance;
        vm.prank(alice);
        registrar.renew{value: 1}(_renewInput(TEST_ID));

        assertGt(proquint.expiry(tokenId), exp, "renewed");
        assertEq(vault.valueOf(TEST_ID), 0, "stake drained");
        assertEq(alice.balance, bal - 1, "exactly the 1 wei shortfall");
    }

    function test_multiYear_renew_chargesWholePrice() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        uint64 exp = proquint.expiry(tokenId);
        uint256 price = 3 * PRICE_PER_YEAR;

        // Deposits require a live record, so fund first, then enter grace (remaining = 0).
        vm.prank(alice);
        vault.deposit{value: price}(TEST_ID);
        vm.warp(uint256(exp) + 1);

        vm.prank(alice);
        registrar.renew(_renewInputYears(TEST_ID, 2));
        assertEq(uint256(proquint.expiry(tokenId)), uint256(exp) + 2 * 365 days);
        assertEq(vault.valueOf(TEST_ID), 0);
    }

    function test_drawOvershoot_isBoundedToRounding() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        uint64 exp = proquint.expiry(tokenId);
        uint256 price = _renewPrice(TEST_ID, uint256(exp) - block.timestamp);

        vm.prank(alice);
        vault.deposit{value: price}(TEST_ID);
        steth.addYield(0.0001 ether); // ~13.7% higher share rate (>1)

        uint256 before = vault.valueOf(TEST_ID);
        uint256 treasuryBefore = steth.balanceOf(treasury);
        vm.prank(alice);
        registrar.renew(_renewInput(TEST_ID));

        uint256 moved = before - vault.valueOf(TEST_ID);
        assertGe(moved, price, "covers the quote");
        assertLe(moved, price + 3, "overshoot bounded to share rounding");
        assertGe(steth.balanceOf(treasury) - treasuryBefore, price, "treasury received at least price");
        assertGt(proquint.expiry(tokenId), exp);
    }

    function test_exitAfterDraws_returnsRemainder() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 1 ether}(TEST_ID);
        vm.prank(alice);
        registrar.renew(_renewInput(TEST_ID));

        uint256 left = vault.valueOf(TEST_ID);
        vm.prank(alice);
        vault.withdraw(TEST_ID, left);
        assertEq(vault.valueOf(TEST_ID), 0);
        assertEq(vault.totalSharesHeld(), 0);
    }

    function test_zeroDeposit_and_zeroWithdraw_revert() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vm.expectRevert(StakeVault.AmountTooLarge.selector);
        vault.deposit{value: 0}(TEST_ID);

        vm.prank(alice);
        vm.expectRevert(StakeVault.NothingStaked.selector);
        vault.withdraw(TEST_ID, 1);
    }

    function test_withdrawMoreThanValue_reverts() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.01 ether}(TEST_ID);
        vm.prank(alice);
        vm.expectRevert(StakeVault.AmountTooLarge.selector);
        vault.withdraw(TEST_ID, 0.01 ether + 1);
    }
}
