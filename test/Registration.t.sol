// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {
    ProquintBaseTest,
    ERC721Acceptor,
    ERC721Rejector,
    BatchTransferCaller,
    BatchRegistrarCaller
} from "./ProquintBase.sol";
import {Config} from "src/Config.sol";
import {Registry} from "src/Registry.sol";
import {Registrar} from "src/Registrar.sol";
import {Proquint} from "src/Proquint.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

contract RevertedCommitBatch {
    function retry(Registry core, bytes32 rejected, bytes32 accepted) external {
        try Registrar(address(core)).commit(rejected) {
            revert("first commit unexpectedly succeeded");
        } catch {}
        Registrar(address(core)).commit(accepted);
    }

    function twoDeployments(Registry first, Registry second, bytes32 commitment) external {
        Registrar(address(first)).commit(commitment);
        Registrar(address(second)).commit(commitment);
    }
}

contract RegistrationTest is ProquintBaseTest {
    // ── Reserved IDs ────────────────────────────────────────────────

    function test_reservedIds() public view {
        // NULL_ID is an unowned tombstone: reads as blank, never a token
        assertEq(_ownerById(bytes4(0)), address(0));
        assertEq(registry.expiry(bytes4(0)), type(uint64).max);

        // CONTROL_ID is a reserved tombstone (not a token)
        assertEq(_ownerById(bytes4(0xffffffff)), address(0));
        assertEq(registry.expiry(bytes4(0xffffffff)), type(uint64).max);

        // Admin is a plain address outside the ERC-721 namespace.
        assertEq(registry.owner(), deployer);
        assertEq(registry.totalSupply(), 0);
    }

    function test_freshSlot_availableAtLowTimestamp() public {
        // Fresh slots read expiry 0 and are available without waiting for epoch + PREMIUM_END.
        vm.warp(2000);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Free));
        assertTrue(registry.available(ID));
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 price = registrar.priceWei(1);
        vm.prank(alice);
        registrar.register{value: price}(_makeInput(1, ID, TEST_SECRET));
        assertEq(registry.ownerOfId(ID), alice);
    }

    function test_maxSupply_excludesTwinIds() public view {
        // Canonical space: 2^16*(2^16+1)/2. Excluding the 2^16 twin IDs leaves 2^31 - 2^15.
        assertEq(registry.MAX_SUPPLY(), 2_147_450_880);
        assertEq(registry.totalSupply(), 0);
    }

    function test_twinId_unavailableAndCannotRegister() public {
        bytes4 TWIN = LibProquint.normalize(bytes4(0x00010001));
        assertTrue(LibProquint.isTwin(TWIN));
        assertFalse(registry.available(TWIN), "twin is never available");
        assertEq(uint8(registry.phase(TWIN)), uint8(Registry.Phase.Reserved), "twin reads reserved");

        bytes32 commitment = registrar.makeCommitment(TWIN, TEST_SECRET, alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 price = registrar.priceWei(1);
        vm.prank(alice);
        vm.expectRevert(Config.NameNotAvailable.selector);
        registrar.register{value: price}(bytes32(abi.encodePacked(uint8(1), TWIN, TEST_SECRET)));
        assertTrue(registrar.commitments(commitment) != 0, "doomed reveal does not consume commitment");
        assertEq(registry.totalSupply(), 0);

        bytes32 reserveCommitment = registrar.makeCommitment(TWIN, TEST_SECRET, bob);
        registrar.commit(reserveCommitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.NameNotAvailable.selector);
        registrar.registerTo{value: price}(bytes32(abi.encodePacked(uint8(1), TWIN, TEST_SECRET)), bob);

        bytes27 premiumSecret = bytes27(uint216(99));
        bytes32 premiumCommitment = registrar.makeCommitment(TWIN, premiumSecret, alice);
        registrar.commit(premiumCommitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.NameNotAvailable.selector);
        registrar.registerPremium{value: price}(bytes32(abi.encodePacked(uint8(1), TWIN, premiumSecret)));
    }

    function test_reservedIds_cannotRenew() public {
        // Tombstones have no owner, so they fail the NotMinted gate before pricing runs.
        bytes5 controlInput = bytes5(abi.encodePacked(uint8(1), bytes4(0xffffffff)));
        vm.prank(alice);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.renew{value: 1 ether}(controlInput);

        bytes5 nullInput = bytes5(abi.encodePacked(uint8(1), bytes4(0)));
        vm.prank(alice);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.renew{value: 1 ether}(nullInput);
    }

    /// @dev The typed full-slot write relies on `Token.owner` at byte 0 and `Token.expiry` at
    ///      byte 20. Pin that compiler-visible layout.
    function test_tokenStorageLayout_ownerThenExpiry() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint64 exp = registry.expiry(tokenId);
        // `_token` is the first Config slot; keys are normalized bytes4 IDs.
        bytes32 raw = vm.load(address(registry), keccak256(abi.encode(LibProquint.normalize(TEST_ID), uint256(0))));
        bytes32 expected = bytes32(uint256(uint160(alice)) | (uint256(exp) << 160));
        assertEq(raw, expected);
    }

    function test_noBatching_revertedAttemptDoesNotConsumeGuard() public {
        RevertedCommitBatch caller = new RevertedCommitBatch();
        bytes32 accepted = keccak256("accepted");
        bytes32 rejected = keccak256("rejected");
        registrar.commit(rejected);
        caller.retry(registry, rejected, accepted);
        assertEq(registrar.commitments(accepted), block.timestamp);
    }

    function test_noBatching_isPerDeployment() public {
        RevertedCommitBatch caller = new RevertedCommitBatch();
        Registry second = Registry(address(new Proquint(deployer)));
        bytes32 commitment = keccak256("independent");
        caller.twoDeployments(registry, second, commitment);
        assertEq(registrar.commitments(commitment), block.timestamp);
        assertEq(Registrar(address(second)).commitments(commitment), block.timestamp);
    }

    // ── Admin ───────────────────────────────────────────────────────

    function test_transferOwnership() public {
        vm.prank(deployer);
        registry.transferOwnership(alice);
        vm.prank(alice);
        registry.setDefaultResolver(bob);
        assertEq(registry.defaultResolver(), bob);
        assertEq(registry.owner(), alice);
    }

    function test_transferOwnership_revert_notControlOwner() public {
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.transferOwnership(alice);
    }

    function test_transferOwnership_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Config.ZeroAddress.selector);
        registry.transferOwnership(address(0));
    }

    function test_name() public view {
        assertEq(registry.name(), "Proquint Name System");
    }

    function test_symbol() public view {
        assertEq(registry.symbol(), "PROQUINT");
    }

    function test_supportsInterface() public view {
        assertTrue(registry.supportsInterface(0x01ffc9a7));
        assertTrue(registry.supportsInterface(0x80ac58cd));
        assertTrue(registry.supportsInterface(0x5b5e139f));
        assertFalse(registry.supportsInterface(0xdeadbeef));
    }

    // ── Commit ──────────────────────────────────────────────────────

    function test_makeCommitment_deterministic() public view {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(registrar.makeCommitment(ID, TEST_SECRET, alice), registrar.makeCommitment(ID, TEST_SECRET, alice));
    }

    function test_commit() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        assertTrue(registrar.commitments(commitment) != 0);
    }

    function test_commit_difficulty_bounds_and_access() public {
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.setCommitmentDifficulty(1, 1);
        vm.prank(deployer);
        vm.expectRevert(Config.InvalidDifficulty.selector);
        registry.setCommitmentDifficulty(12, 33);
        vm.prank(deployer);
        vm.expectRevert(Config.InvalidDifficulty.selector);
        registry.setCommitmentDifficulty(13, 12);
        vm.prank(deployer);
        registry.setCommitmentDifficulty(12, 16);
        assertEq(registry.minCommitmentBits(), 12);
        assertEq(registry.maxCommitmentBits(), 16);
        assertEq(registry.commitmentBits(), 12);
    }

    function test_commit_zero_difficulty_accepts_unmined_commitment() public {
        assertEq(registry.minCommitmentBits(), 0);
        bytes32 commitment = registrar.makeCommitment(TEST_ID, TEST_SECRET, alice);
        registrar.commit(commitment);
        assertEq(registrar.commitments(commitment), block.timestamp);
    }

    function test_register_recordsRateWhenDynamicEnabled() public {
        vm.prank(deployer);
        registry.setCommitmentDifficulty(0, 16);
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registrar.registrationsThisHour(), 1);
        assertEq(registry.commitmentBits(), 0, "one registration is below the first step");
    }

    function test_commit_free() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        registrar.commit(commitment);
        assertEq(alice.balance, balBefore);
        assertEq(address(registrar).balance, 0);
    }

    function test_makeCommitment_different_recipients() public view {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 c1 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 c2 = registrar.makeCommitment(ID, TEST_SECRET, bob);
        assertTrue(c1 != c2);
    }

    function test_makeCommitment_bindsContractAndChain() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 expected = keccak256(abi.encodePacked(ID, TEST_SECRET, alice, address(registrar), block.chainid));
        assertEq(registrar.makeCommitment(ID, TEST_SECRET, alice), expected);

        bytes32 before = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 node = registry.getNode(ID);
        uint256 tokenId = _tokenId(ID);
        vm.chainId(999);
        assertTrue(registrar.makeCommitment(ID, TEST_SECRET, alice) != before, "chain id is bound");
        assertEq(registry.getNode(ID), node, "node is not chain-domain-separated");
        assertEq(_tokenId(ID), tokenId, "token ID is not chain-domain-separated");
    }

    function test_commit_revert_duplicate_fresh() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        // Immediate re-commit should fail (not expired yet)
        vm.prank(alice);
        vm.expectRevert(Config.CommitmentExists.selector);
        registrar.commit(commitment);
    }

    function test_commit_allows_reuse_after_expiry() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MAX_COMMITMENT_AGE + 1);
        // Should succeed now
        vm.prank(alice);
        registrar.commit(commitment);
    }

    function test_commit_revert_batchedCommit() public {
        // Two commits bundled in one tx — the tstore guard reverts the second call.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 c1 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 c2 = registrar.makeCommitment(LibProquint.normalize(bytes4(0x00030004)), TEST_SECRET, alice);
        BatchRegistrarCaller batcher = new BatchRegistrarCaller();
        vm.prank(alice);
        vm.expectRevert(Config.BatchedCallDisallowed.selector);
        batcher.commitTwo(registrar, c1, c2);
    }

    function test_register_revert_batchedCommitReveal() public {
        // commit + register in one tx — the guard reverts `register` before the reveal checks,
        // so a bundled call can never skip the commit-reveal delay.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        BatchRegistrarCaller batcher = new BatchRegistrarCaller();
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, address(batcher));
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        uint256 price = _estimateFee(1, ID);
        vm.prank(alice);
        vm.expectRevert(Config.BatchedCallDisallowed.selector);
        batcher.commitAndRegister{value: price}(registrar, commitment, input, price);
    }

    function test_register_revert_batchedPrecommittedReveals() public {
        // Even aged, independent commitments cannot be revealed in one transaction.
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(77));
        address batcher = address(new BatchRegistrarCaller());
        vm.deal(batcher, 10 ether);
        bytes32 c1 = registrar.makeCommitment(LibProquint.normalize(TEST_ID), TEST_SECRET, batcher);
        bytes32 c2 = registrar.makeCommitment(ID2, secret2, batcher);
        vm.prank(batcher);
        registrar.commit(c1);
        vm.prank(batcher);
        registrar.commit(c2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.expectRevert(Config.BatchedCallDisallowed.selector);
        BatchRegistrarCaller(batcher)
            .registerToTwo(
                registrar,
                _makeInput(1, LibProquint.normalize(TEST_ID), TEST_SECRET),
                _makeInput(1, ID2, secret2),
                _estimateFee(1, LibProquint.normalize(TEST_ID)),
                _estimateFee(1, ID2),
                batcher
            );
        assertEq(registry.ownerOfId(LibProquint.normalize(TEST_ID)), address(0));
        assertEq(registry.ownerOfId(ID2), address(0));
        assertEq(registry.balanceOf(batcher), 0);
    }

    // ── Register (primary) ──────────────────────────────────────────

    function test_register() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(tokenId), alice);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.totalSupply(), 1);
        assertEq(registry.primaryOf(alice), LibProquint.normalize(TEST_ID));
    }

    function test_register_afterGraceAndPremium_sameOwner() public {
        uint256 firstToken = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        // During grace/premium the record is still non-zero and owned.
        vm.warp(exp + GRACE_PERIOD + 1);
        assertEq(registry.expiry(ID), exp, "raw deadline during grace/premium");
        assertEq(registry.ownerOf(firstToken), alice);

        // Past grace + premium the record reads as 0 and is available again. The stale primary must
        // not block the original owner from re-registering.
        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        assertEq(registry.expiry(ID), 0, "available reads as 0");

        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(_tokenId(ID)), alice);
        assertEq(registry.balanceOf(alice), 1, "old token burned, new one minted");
        assertEq(registry.primaryOf(alice), ID);
    }

    function test_register_afterGraceAndPremium_newOwner() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.balanceOf(alice), 0, "expired token burned on re-registration");
        assertEq(registry.primaryOf(alice), bytes4(0), "old owner's primary pointer cleared");
        assertEq(registry.primaryOf(bob), ID);
    }

    function test_register_revert_alreadyHasPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);
    }

    function test_register_deadPrimary_autoCleared() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        // Let TEST_ID die completely (past grace + premium) — the pointer is dead weight
        vm.warp(registry.expiry(TEST_ID) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1);
        // Registering a different id auto-clears the dead pointer instead of reverting HasPrimary
        _commitAndRegister(alice, ID2, 1, bytes27(uint216(77)));
        assertEq(registry.primaryOf(alice), ID2);
    }

    function test_register_revert_premiumPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        // In premium the name is still the owner's — the pointer is not dead yet
        vm.warp(registry.expiry(TEST_ID) + GRACE_PERIOD + 1);
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);
    }

    function test_register_revert_nullId() public {
        bytes32 input = _makeInput(1, bytes4(0), TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(bytes4(0), TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.NameNotAvailable.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_insufficientFee() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientPayment.selector);
        registrar.register{value: 0}(input);
    }

    function test_register_revert_invalidYears_zero() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(0, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_tooNew() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        // Don't wait — try immediately
        vm.prank(alice);
        vm.expectRevert(Config.CommitmentTooNew.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_tooOld() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MAX_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.CommitmentTooOld.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_refunds_excess() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 fee = _estimateFee(1, ID);
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        registrar.register{value: 10 ether}(input);
        assertEq(alice.balance, balBefore - fee, "should refund excess");
    }

    // ── RegisterReserve ─────────────────────────────────────────────

    function test_registerTo() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.balanceOf(bob), 1);
        assertEq(registry.primaryOf(bob), bytes4(0));
    }

    function test_registerTo_revert_zeroAddress() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, address(0));
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.ZeroAddress.selector);
        registrar.registerTo{value: 1 ether}(input, address(0));
    }

    /// @dev Third-party reserve registration changes ownership, not the recipient's primary.
    function test_registerTo_unsolicited_isReserve() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, bob);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(alice);
        registrar.registerTo{value: 1 ether}(input, bob);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.primaryOf(bob), bytes4(0));
        assertEq(registry.balanceOf(bob), 1);
        uint256 feesBefore = address(registrar).balance;
        vm.prank(bob);
        registrar.burn(ID);
        assertEq(registry.balanceOf(bob), 0);
        assertEq(
            address(registrar).balance, feesBefore - PRICE_PER_YEAR, "active rejection pays remaining base coverage"
        );
    }

    /// @dev Self-minted reserve does not set the caller's primary.
    function test_registerTo_toSelf_isReserve() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(alice);
        registrar.registerTo{value: 1 ether}(input, alice);
        assertEq(registry.ownerOf(_tokenId(ID)), alice);
        assertEq(registry.primaryOf(alice), bytes4(0));
    }

    function test_constructor_revert_zeroOwner() public {
        vm.expectRevert(Config.ZeroAddress.selector);
        new Proquint(address(0));
    }

    function test_registerTo_revert_insufficientFee() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        registrar.commit(registrar.makeCommitment(ID, TEST_SECRET, bob));
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 price = registrar.priceWei(1);
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientPayment.selector);
        registrar.registerTo{value: price - 1}(input, bob);
    }

    function test_registerTo_reclaimClearsPreviousPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(uint256(registry.expiry(ID)) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1);

        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        assertEq(registry.primaryOf(alice), bytes4(0), "previous owner primary cleared");
        assertEq(registry.balanceOf(alice), 0);
        assertEq(registry.ownerOfId(ID), bob);
        assertEq(registry.primaryOf(bob), bytes4(0));
    }

    function test_registerTo_selfReclaim_balanceUnchanged() public {
        _registerToReserve(alice, alice, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.totalSupply(), 1);

        vm.warp(uint256(registry.expiry(ID)) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1);
        bytes27 secret2 = bytes27(uint216(77));
        registrar.commit(registrar.makeCommitment(ID, secret2, alice));
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        registrar.registerTo{value: 1 ether}(_makeInput(1, ID, secret2), alice);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.totalSupply(), 1);
        assertEq(registry.ownerOfId(ID), alice);
    }

    function test_registerPremium_selfReregistration_keepsPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        uint256 premiumAt = uint256(exp) + uint256(GRACE_PERIOD) + 1;
        vm.warp(premiumAt);
        bytes27 secret2 = bytes27(uint216(88));
        registrar.commit(registrar.makeCommitment(ID, secret2, alice));
        vm.warp(premiumAt + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        registrar.registerPremium{value: 70 ether}(_makeInput(1, ID, secret2));
        assertEq(registry.ownerOfId(ID), alice);
        assertEq(registry.primaryOf(alice), ID);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.totalSupply(), 1);
        assertGt(registry.expiry(ID), block.timestamp + REGISTRATION_PERIOD - 1);
    }

    function test_registerPremium_deadPrimaryAutoCleared() public {
        bytes4 IDA = LibProquint.normalize(TEST_ID);
        bytes4 IDB = LibProquint.normalize(bytes4(0x00030004));
        uint256 tokenA = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.primaryOf(alice), IDA);
        uint256 expA = registry.expiry(tokenA);

        vm.warp(block.timestamp + 100 days);
        _registerToReserve(alice, alice, bytes4(0x00030004), bytes27(uint216(55)));
        uint256 tokenB = _tokenId(IDB);
        uint256 expB = registry.expiry(tokenB);
        assertGt(expB, expA);

        // At B's premium start, A is already fully free while B is still in its premium window.
        uint256 premiumAt = uint256(expB) + uint256(GRACE_PERIOD) + 1;
        vm.warp(premiumAt);
        bytes27 secretB = bytes27(uint216(66));
        registrar.commit(registrar.makeCommitment(IDB, secretB, alice));
        vm.warp(premiumAt + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        registrar.registerPremium{value: 70 ether}(_makeInput(1, IDB, secretB));
        assertEq(registry.ownerOfId(IDB), alice);
        assertEq(registry.primaryOf(alice), IDB, "dead primary A replaced by B");
        assertEq(registry.balanceOf(alice), 2, "lapsed A remains counted until reclaimed/burned");
    }

    function test_registerPremium_revert_insufficientPayment() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(uint256(registry.expiry(ID)) + uint256(GRACE_PERIOD) + 1);
        bytes27 secret2 = bytes27(uint216(11));
        registrar.commit(registrar.makeCommitment(ID, secret2, alice));
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientPayment.selector);
        registrar.registerPremium{value: 1 wei}(_makeInput(1, ID, secret2));
    }

    function test_registerPremium_revert_invalidYears() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(uint256(registry.expiry(ID)) + uint256(GRACE_PERIOD) + 1);
        bytes27 secret2 = bytes27(uint216(12));
        registrar.commit(registrar.makeCommitment(ID, secret2, alice));
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.registerPremium{value: 70 ether}(_makeInput(0, ID, secret2));
    }

    function test_register_hasPrimary_doesNotConsumeCommitment() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(alice);
        vm.expectRevert(Config.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);

        // The commitment survives the doomed reveal: clearing the primary lets it succeed.
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registrar.register{value: 1 ether}(input2);
        assertEq(registry.ownerOfId(ID2), alice);
    }
}
