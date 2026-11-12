// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Config} from "src/Config.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {StakeVault} from "src/stake/StakeVault.sol";
import {StakeBaseTest, MockStETH, RevertingVault} from "./StakeBase.sol";

contract StakeTest is StakeBaseTest {
    /* ── Module unit behaviour ─────────────────────────────────────── */

    function test_deposit_requiresNameOwner() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        vm.expectRevert(StakeVault.NotOwner.selector);
        vault.deposit{value: 0.01 ether}(TEST_ID);
    }

    function test_deposit_and_valueOf() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        assertEq(vault.valueOf(TEST_ID), 0.02 ether);
        assertEq(vault.entitledOf(TEST_ID), alice);

        steth.addYield(0.002 ether);
        assertApproxEqAbs(vault.valueOf(TEST_ID), 0.022 ether, 2);
    }

    function test_withdraw_returnsStEth() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        vm.prank(alice);
        vault.withdraw(TEST_ID, 0.005 ether);
        assertApproxEqAbs(vault.valueOf(TEST_ID), 0.015 ether, 2);
        assertApproxEqAbs(steth.balanceOf(alice), 0.005 ether, 2);
    }

    function test_withdraw_fullValue_roundsSafely() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);
        uint256 value = vault.valueOf(TEST_ID);
        vm.prank(alice);
        vault.withdraw(TEST_ID, value);
        assertEq(vault.valueOf(TEST_ID), 0);
        assertApproxEqAbs(steth.balanceOf(alice), 0.02 ether, 2);
    }

    function test_withdraw_onlyEntitled() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);
        vm.prank(bob);
        vm.expectRevert(StakeVault.NotOwner.selector);
        vault.withdraw(TEST_ID, 0.001 ether);
    }

    function test_payRenewal_onlyProquint() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);
        vm.expectRevert(StakeVault.NotProquint.selector);
        vault.payRenewal(TEST_ID, 0.001 ether);
    }

    /* ── Renewal integration ───────────────────────────────────────── */

    function test_renew_isFullyFundedByStake() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        uint64 exp = proquint.expiry(tokenId);
        uint256 price = _renewPrice(TEST_ID, uint256(exp) - block.timestamp);
        uint256 stakeBefore = vault.valueOf(TEST_ID);
        uint256 treasuryBefore = steth.balanceOf(treasury);

        // No ETH sent: the stake covers the whole renewal.
        vm.prank(alice);
        registrar.renew(_renewInput(TEST_ID));

        assertGt(proquint.expiry(tokenId), exp, "expiry extended");
        assertApproxEqAbs(vault.valueOf(TEST_ID), stakeBefore - price, 4, "stake drawn");
        assertApproxEqAbs(steth.balanceOf(treasury) - treasuryBefore, price, 4, "treasury paid");
    }

    function test_renew_shortfallPaidByCaller() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.0001 ether}(TEST_ID);

        uint64 exp = proquint.expiry(tokenId);
        uint256 price = _renewPrice(TEST_ID, uint256(exp) - block.timestamp);
        assertGt(price, 0.0001 ether);

        vm.prank(alice);
        registrar.renew{value: price - 0.0001 ether}(_renewInput(TEST_ID));
        assertGt(proquint.expiry(tokenId), exp);
        assertEq(vault.valueOf(TEST_ID), 0, "stake fully drawn");
    }

    function test_renew_disabledWithoutVault() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(deployer);
        proquint.setStakeVault(address(0));
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientPayment.selector);
        registrar.renew(_renewInput(TEST_ID));
        assertEq(proquint.expiry(tokenId), proquint.expiry(tokenId));
    }

    function test_renew_survivesRevertingVault() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        RevertingVault bad = new RevertingVault(address(proquint));
        vm.prank(deployer);
        proquint.setStakeVault(address(bad));

        uint64 exp = proquint.expiry(tokenId);
        uint256 price = _renewPrice(TEST_ID, uint256(exp) - block.timestamp);
        vm.prank(alice);
        registrar.renew{value: price}(_renewInput(TEST_ID));
        assertGt(proquint.expiry(tokenId), exp, "full payment path still works");
    }

    /* ── Fuzz ──────────────────────────────────────────────────────── */

    function testFuzz_depositWithdraw_roundTrip(uint96 amount) public {
        amount = uint96(bound(amount, 1, 5 ether));
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: amount}(TEST_ID);

        uint256 value = vault.valueOf(TEST_ID);
        uint256 before = steth.balanceOf(alice);
        vm.prank(alice);
        vault.withdraw(TEST_ID, value);

        assertEq(vault.valueOf(TEST_ID), 0, "no dust");
        assertApproxEqAbs(steth.balanceOf(alice) - before, amount, 2, "round trip");
    }

    function testFuzz_payRenewal_neverExceedsCap(uint96 stakeAmount, uint96 cap) public {
        stakeAmount = uint96(bound(stakeAmount, 1, 5 ether));
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: stakeAmount}(TEST_ID);

        uint256 value = vault.valueOf(TEST_ID);
        uint256 effectiveCap = bound(cap, 0, value);
        vm.prank(address(proquint));
        uint256 paid = vault.payRenewal(TEST_ID, effectiveCap);

        assertLe(paid, effectiveCap, "never above cap");
        assertLe(paid, value, "never above stake value");
        assertLe(vault.valueOf(TEST_ID), value - paid + 2, "stake drawn by what was paid");
    }

    /* ── Claim paths ───────────────────────────────────────────────── */

    function test_claim_returnsStakeOnBurn() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        vm.prank(alice);
        proquint.clearPrimary();
        vm.prank(alice);
        registrar.rejectReserve(TEST_ID);

        assertEq(vault.valueOf(TEST_ID), 0);
        assertApproxEqAbs(steth.balanceOf(alice), 0.02 ether, 2, "stake returned");
    }

    function test_claim_paysOldOwnerOnReclaim() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        // Fully lapsed: anyone may re-register. Alice keeps the stake, bob starts at zero.
        vm.warp(block.timestamp + REGISTRATION_PERIOD + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        _register(bob, TEST_ID, TEST_SECRET);

        assertEq(vault.valueOf(TEST_ID), 0, "newcomer inherits nothing");
        assertApproxEqAbs(steth.balanceOf(alice), 0.02 ether, 2, "old owner paid");
        assertEq(proquint.ownerOf(uint256(uint32(TEST_ID))), bob);
    }

    function test_claim_paysHolderOnCleanReserve() public {
        // Reserve burn is permissionless; the hook must release the stake at burn time so a
        // later fresh registration can never inherit it.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(bob);
        proquint.setAcceptsReserves(true);
        bytes32 input = bytes32(abi.encodePacked(uint8(1), ID, TEST_SECRET));
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, bob);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        registrar.registerReserve{value: PRICE_PER_YEAR + 0.05 ether}(input, bob);

        vm.prank(bob);
        vault.deposit{value: 0.02 ether}(ID);
        vm.warp(block.timestamp + REGISTRATION_PERIOD + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        uint256 before = steth.balanceOf(bob);
        proquint.cleanReserve(ID);
        assertGt(steth.balanceOf(bob), before, "holder paid at burn");
        assertEq(vault.valueOf(ID), 0);

        // A newcomer registering the freed id starts from zero.
        _register(alice, TEST_ID, TEST_SECRET);
        assertEq(vault.valueOf(TEST_ID), 0);
    }

    /* ── Adversarial regressions ───────────────────────────────────── */

    function test_renew_nonOwnerCannotSpendStake() public {
        uint256 tokenId = _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);
        uint256 stakeBefore = vault.valueOf(TEST_ID);

        uint64 exp = proquint.expiry(tokenId);
        uint256 price = _renewPrice(TEST_ID, uint256(exp) - block.timestamp);
        // Bob renews with fresh ETH: the stake is untouched.
        vm.prank(bob);
        registrar.renew{value: price}(_renewInput(TEST_ID));

        assertGt(proquint.expiry(tokenId), exp);
        assertEq(vault.valueOf(TEST_ID), stakeBefore, "stake untouched by outsider");
    }

    function test_claim_pausedLido_pinsPayeeToOldOwner() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);

        vm.warp(block.timestamp + REGISTRATION_PERIOD + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        steth.setPaused(true); // Lido stopped: transfers revert

        // Bob reclaims; the claim cannot transfer and must pin the beneficiary to Alice.
        _register(bob, TEST_ID, TEST_SECRET);
        assertEq(vault.pendingPayee(uint256(uint32(TEST_ID))), alice, "pending payee pinned");
        assertEq(vault.entitledOf(TEST_ID), alice);

        steth.setPaused(false);
        vm.prank(bob);
        vm.expectRevert(StakeVault.NotOwner.selector);
        vault.withdraw(TEST_ID, 0.001 ether);

        uint256 before = steth.balanceOf(alice);
        vault.claim(TEST_ID);
        assertGt(steth.balanceOf(alice), before, "old owner paid");
        assertEq(vault.valueOf(TEST_ID), 0);
        assertEq(vault.pendingPayee(uint256(uint32(TEST_ID))), address(0));
    }

    function test_deposit_revertsOnBurnedRecord() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        proquint.clearPrimary();
        vm.prank(alice);
        registrar.rejectReserve(TEST_ID);

        vm.prank(alice);
        vm.expectRevert(StakeVault.NameNotLive.selector);
        vault.deposit{value: 0.01 ether}(TEST_ID);
    }

    function test_depositStEth_usesTokenAllowance() public {
        _register(alice, TEST_ID, TEST_SECRET);
        vm.startPrank(alice);
        steth.submit{value: 0.02 ether}(address(0)); // hold stETH to deposit
        steth.approve(address(vault), 0.01 ether);
        vault.depositStEth(TEST_ID, 0.01 ether);
        vm.stopPrank();
        assertApproxEqAbs(vault.valueOf(TEST_ID), 0.01 ether, 2);
    }

    function test_setStakeVault_guards() public {
        // A vault bound to another deployment is rejected.
        Proquint other = new Proquint(deployer);
        StakeVault foreign = new StakeVault(address(steth), address(other), treasury);
        vm.prank(deployer);
        vm.expectRevert(Config.InvalidStakeVault.selector);
        proquint.setStakeVault(address(foreign));

        // Rotation is refused while positions are open.
        _register(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        vault.deposit{value: 0.02 ether}(TEST_ID);
        vm.prank(deployer);
        vm.expectRevert(Config.StakeOutstanding.selector);
        proquint.setStakeVault(address(0));
    }
}
