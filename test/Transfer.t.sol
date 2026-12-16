// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {
    ProquintBaseTest,
    ERC721Acceptor,
    ERC721Rejector,
    WrongSelectorReceiver,
    BatchTransferCaller,
    BatchRegistrarCaller
} from "./ProquintBase.sol";
import {IERC721Receiver} from "src/ERC721.sol";
import {Proquint} from "src/Proquint.sol";
import {Config} from "src/Config.sol";
import {Registry} from "src/Registry.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

contract PrimaryOnReceive is IERC721Receiver {
    Proquint immutable core;
    bytes4 immutable id;
    bool public sawConsistentState;

    constructor(Proquint core_, bytes4 id_) {
        core = core_;
        id = id_;
    }

    function onERC721Received(address, address, uint256 tokenId, bytes calldata) external returns (bytes4) {
        require(msg.sender == address(core));
        sawConsistentState = core.ownerOf(tokenId) == address(this) && core.balanceOf(address(this)) == 1
            && core.getApproved(tokenId) == address(0);
        core.setPrimary(id);
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract TransferTest is ProquintBaseTest {
    // ── Primary (reverse registrar) ─────────────────────────────────

    function test_setPrimary() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(bob);
        registry.setPrimary(ID);
        assertEq(registry.primaryOf(bob), ID);
    }

    function test_setPrimary_revert_notOwner() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(carol);
        vm.expectRevert(Config.NotOwner.selector);
        registry.setPrimary(ID);
    }

    function test_setPrimary_revert_expired() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + 1);
        vm.prank(bob);
        vm.expectRevert(Config.Expired.selector);
        registry.setPrimary(ID);
    }

    function test_clearPrimary_unlocks() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        vm.prank(alice);
        registry.clearPrimary();
        assertEq(registry.primaryOf(alice), bytes4(0));
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.expiry(ID), exp, "clearPrimary is not a transfer");
    }

    function test_setPrimary_switch() public {
        uint256 primaryTokenId = _commitAndRegister(bob, bytes4(0x00050006), 1, bytes27(uint216(55)));
        bytes4 primaryId = LibProquint.normalize(bytes4(0x00050006));
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        uint64 primaryExp = registry.expiry(primaryId);
        vm.prank(bob);
        registry.setPrimary(ID);

        assertEq(registry.primaryOf(bob), ID);
        assertEq(registry.expiry(primaryId), primaryExp, "switch is not a transfer");
        assertEq(registry.balanceOf(bob), 2);
        assertEq(registry.ownerOf(primaryTokenId), bob);
    }

    // ── Primary transfer lock ───────────────────────────────────────

    function test_transfer_revert_primaryLocked() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        vm.expectRevert(Config.PrimaryLocked.selector);
        registry.transferFrom(alice, bob, tokenId);
    }

    // ── Transfers + fee ─────────────────────────────────────────────

    function test_transferFrom() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 expiryBefore = registry.expiry(ID);

        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);

        assertEq(registry.ownerOf(tokenId), bob);
        assertEq(registry.balanceOf(alice), 0);
        assertEq(registry.balanceOf(bob), 1);
        assertEq(registry.expiry(ID), expiryBefore - DEFAULT_FEE, "receiver-side fee");
    }

    function test_transferFrom_revert_self() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 expiryBefore = registry.expiry(ID);

        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.approve(bob, tokenId);
        vm.prank(alice);
        vm.expectRevert(Config.TransferToSelf.selector);
        registry.transferFrom(alice, alice, tokenId);

        assertEq(registry.ownerOf(tokenId), alice);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.expiry(ID), expiryBefore, "reverted transfer leaves expiry unchanged");
        assertEq(registry.getApproved(tokenId), bob, "reverted transfer retains approval");
    }

    function test_transferFrom_revert_self_approvedOperator() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.approve(bob, tokenId);
        vm.prank(bob);
        vm.expectRevert(Config.TransferToSelf.selector);
        registry.transferFrom(alice, alice, tokenId);
        assertEq(registry.getApproved(tokenId), bob);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_transferFrom_revert_self_primary() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        vm.expectRevert(Config.TransferToSelf.selector);
        registry.transferFrom(alice, alice, tokenId);
    }

    function test_safeTransferFrom_revert_self() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        vm.expectRevert(Config.TransferToSelf.selector);
        registry.safeTransferFrom(alice, alice, tokenId);
    }

    function test_transferFrom_revert_toZero() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        vm.expectRevert(Config.TransferToZeroAddress.selector);
        registry.transferFrom(alice, address(0), tokenId);
    }

    function test_transferFrom_revert_unminted() public {
        // An unknown token must raise the ERC-721 `NonexistentToken`, not the registry's `Expired`.
        uint256 tokenId = _tokenId(LibProquint.normalize(bytes4(0x12345678)));
        vm.prank(alice);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.transferFrom(alice, bob, tokenId);
    }

    function test_transferFrom_reserveToReserve() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint256 tokenId = _tokenId(ID);

        vm.prank(bob);
        registry.transferFrom(bob, carol, tokenId);

        assertEq(registry.ownerOf(tokenId), carol);
        assertEq(registry.balanceOf(bob), 0);
        assertEq(registry.balanceOf(carol), 1);
    }

    function test_transferFrom_revert_expired() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(alice);
        registry.clearPrimary();
        vm.warp(registry.expiry(ID) + 1);
        vm.prank(alice);
        vm.expectRevert(Config.Expired.selector);
        registry.transferFrom(alice, bob, tokenId);
    }

    function test_transferFrom_approved() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.approve(bob, tokenId);
        assertEq(registry.getApproved(tokenId), bob);
        vm.prank(bob);
        registry.transferFrom(alice, carol, tokenId);
        assertEq(registry.ownerOf(tokenId), carol);
        assertEq(registry.getApproved(tokenId), address(0));
    }

    function test_transferFrom_approvedForAll() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.setApprovalForAll(bob, true);
        vm.prank(bob);
        registry.transferFrom(alice, carol, tokenId);
        assertEq(registry.ownerOf(tokenId), carol);
    }

    function test_transferFrom_revert_notApproved() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(bob);
        vm.expectRevert(Config.NotOwnerNorApproved.selector);
        registry.transferFrom(alice, bob, tokenId);
    }

    function test_safeTransferFrom_toEOA() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.safeTransferFrom(alice, bob, tokenId);
        assertEq(registry.ownerOf(tokenId), bob);
    }

    function test_transferFrom_canBeBatched() public {
        // noBatching only guards the Registrar commit/register paths — token transfers are batchable.
        uint256 first = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 secondId = LibProquint.normalize(bytes4(0x00030004));
        _registerToReserve(alice, alice, secondId, bytes27(uint216(43)));
        uint256 second = _tokenId(secondId);

        vm.prank(alice);
        registry.clearPrimary();

        BatchTransferCaller batcher = new BatchTransferCaller();
        vm.prank(alice);
        registry.setApprovalForAll(address(batcher), true);
        batcher.transferTwo(registry, alice, bob, first, second);

        assertEq(registry.ownerOf(first), bob);
        assertEq(registry.ownerOf(second), bob);
        assertEq(registry.balanceOf(bob), 2);
    }

    function test_safeTransferFrom_toContract() public {
        ERC721Acceptor acceptor = new ERC721Acceptor();
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.safeTransferFrom(alice, address(acceptor), tokenId);
        assertEq(registry.ownerOf(tokenId), address(acceptor));
    }

    function test_safeTransferFrom_callbackSeesFinalStateAndCanSetPrimary() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint64 previousExpiry = registry.expiry(TEST_ID);
        PrimaryOnReceive receiver = new PrimaryOnReceive(registry, TEST_ID);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.approve(bob, tokenId);

        vm.prank(alice);
        registry.safeTransferFrom(alice, address(receiver), tokenId);

        assertTrue(receiver.sawConsistentState());
        assertEq(registry.ownerOf(tokenId), address(receiver));
        assertEq(registry.balanceOf(alice), 0);
        assertEq(registry.primaryOf(address(receiver)), LibProquint.normalize(TEST_ID));
        assertEq(registry.expiry(TEST_ID), previousExpiry - DEFAULT_FEE);
        vm.prank(address(receiver));
        vm.expectRevert(Config.PrimaryLocked.selector);
        registry.transferFrom(address(receiver), bob, tokenId);
    }

    function test_safeTransferFrom_revert_unsafeRecipient() public {
        ERC721Rejector rejector = new ERC721Rejector();
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        vm.expectRevert(Config.UnsafeRecipient.selector);
        registry.safeTransferFrom(alice, address(rejector), tokenId);
    }

    // ── Balance / approvals ─────────────────────────────────────────

    function test_balanceOf() public {
        assertEq(registry.balanceOf(alice), 0);
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.balanceOf(alice), 1);
        _registerToReserve(alice, alice, bytes4(0x00030004), bytes27(uint216(7)));
        assertEq(registry.balanceOf(alice), 2);
    }

    function test_balanceOf_zeroAddress() public {
        vm.expectRevert(Config.InvalidOwner.selector);
        registry.balanceOf(address(0));
    }

    function test_ownerOf_revert_notMinted() public {
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(TEST_ID));
    }

    function test_getApproved_revert_notMinted() public {
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.getApproved(_tokenId(TEST_ID));
    }

    function test_approve_revert_unauthorized() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(bob);
        vm.expectRevert(Config.NotOwnerNorApproved.selector);
        registry.approve(carol, tokenId);
    }

    function test_approve_revert_currentOwner() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        vm.expectRevert(Config.ApprovalToCurrentOwner.selector);
        registry.approve(alice, tokenId);
        assertEq(registry.getApproved(tokenId), address(0));
    }

    function test_approve_revert_currentOwner_fromOperator() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.setApprovalForAll(bob, true);
        vm.prank(bob);
        vm.expectRevert(Config.ApprovalToCurrentOwner.selector);
        registry.approve(alice, tokenId);
        assertEq(registry.getApproved(tokenId), address(0));
    }

    function test_setApprovalForAll_revert_self() public {
        vm.prank(alice);
        vm.expectRevert(Config.InvalidOperator.selector);
        registry.setApprovalForAll(alice, true);
    }

    function test_approve_toZero_clears() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.approve(bob, tokenId);
        assertEq(registry.getApproved(tokenId), bob);
        vm.prank(alice);
        registry.approve(address(0), tokenId);
        assertEq(registry.getApproved(tokenId), address(0));
    }

    function test_transferFrom_revert_incorrectOwner() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.approve(bob, tokenId);
        vm.prank(bob);
        vm.expectRevert(Config.TransferFromIncorrectOwner.selector);
        registry.transferFrom(bob, carol, tokenId);
    }

    function test_safeTransferFrom_revert_wrongSelector() public {
        WrongSelectorReceiver receiver = new WrongSelectorReceiver();
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        vm.expectRevert(Config.UnsafeRecipient.selector);
        registry.safeTransferFrom(alice, address(receiver), tokenId);
    }

    function test_safeTransferFrom_withData() public {
        ERC721Acceptor acceptor = new ERC721Acceptor();
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.safeTransferFrom(alice, address(acceptor), tokenId, hex"1234");
        assertEq(registry.ownerOf(tokenId), address(acceptor));
    }

    function test_isApprovedForAll() public {
        assertFalse(registry.isApprovedForAll(alice, bob));
        vm.prank(alice);
        registry.setApprovalForAll(bob, true);
        assertTrue(registry.isApprovedForAll(alice, bob));
    }
}
