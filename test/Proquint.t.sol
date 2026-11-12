// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {IERC721Receiver} from "src/ERC721.sol";
import {Config} from "src/Config.sol";
import {Proquint} from "src/Proquint.sol";
import {Registry} from "src/Registry.sol";
import {Registrar} from "src/Registrar.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {TokenURI} from "src/utils/TokenURI.sol";

/// @dev ERC721 receiver that accepts tokens.
contract ERC721Acceptor is IERC721Receiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @dev ERC721 receiver that rejects tokens.
contract ERC721Rejector {
    // No onERC721Received — will revert
}

contract BatchTransferCaller {
    function transferTwo(Proquint registry, address from, address to, uint256 first, uint256 second) external {
        registry.transferFrom(from, to, first);
        registry.transferFrom(from, to, second);
    }
}

/// @dev Bundles registrar calls into one transaction to exercise the noBatching tstore guard.
contract BatchRegistrarCaller {
    function commitTwo(Registrar registrar_, bytes32 first, bytes32 second) external payable {
        registrar_.commit{value: msg.value / 2}(first);
        registrar_.commit{value: msg.value - msg.value / 2}(second);
    }

    function commitAndRegister(Registrar registrar_, bytes32 commitment, bytes32 input, uint256 price)
        external
        payable
    {
        registrar_.commit{value: msg.value - price}(commitment);
        registrar_.register{value: price}(input);
    }
}

contract ProquintTest is Test {
    Proquint public registry;
    Registrar public registrar;
    UniversalResolver public resolver;

    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public carol = makeAddr("carol");

    // Test proquint: 0x00010002 (already normalized: 0x0001 < 0x0002)
    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));
    uint256 constant CONTROL_ID = 0xffffffff;

    // ── Constants mirrored from Registrar/Registry ──
    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 constant MAX_COMMITMENT_AGE = 25 minutes;
    uint256 constant COMMIT_FEE = 1e12; // 1 szabo
    uint256 constant PRICE_PER_YEAR = 0.000365 ether; // 1 szabo/day
    uint256 constant TWIN_MULTIPLIER = 5;
    uint64 constant GRACE_PERIOD = 300 days;
    uint64 constant PREMIUM_PERIOD = 65 days;
    uint64 constant DEFAULT_FEE = 7 days;
    uint256 constant REGISTRATION_PERIOD = 365 days;

    function setUp() public {
        vm.warp(1_700_000_000);
        registry = new Proquint(deployer);
        // Registrar is an abstract component of Proquint — the registrar IS the same contract.
        registrar = Registrar(address(registry));
        resolver = new UniversalResolver(address(registry));
        vm.prank(deployer);
        registry.setDefaultResolver(address(resolver));
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    // ── Helpers ─────────────────────────────────────────────────────

    function _makeInput(uint8 yrs, bytes4 id, bytes27 secret) internal pure returns (bytes32) {
        return bytes32(abi.encodePacked(yrs, id, secret));
    }

    function _commitAndRegister(address user, bytes4 id, uint8 yrs, bytes27 secret) internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = _makeInput(yrs, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, user);
        vm.prank(user);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 fee = _estimateFee(yrs, ID);
        vm.prank(user);
        registrar.register{value: fee + 0.1 ether}(input);
        tokenId = uint256(uint32(ID));
    }

    function _registerToReserve(address sender, address receiver, bytes4 id, bytes27 secret) internal {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, receiver);
        vm.prank(sender);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 fee = _estimateFee(1, ID);
        // An unsolicited reserve mint requires the recipient to have opted in.
        _acceptReserves(receiver);
        vm.prank(sender);
        registrar.registerReserve{value: fee + 0.1 ether}(input, receiver);
    }

    /// @dev Opt an address in to reserve/premium mints from someone else
    ///      (`registerReserve` / `registerPremium` with `to != msg.sender`).
    function _acceptReserves(address who) internal {
        vm.prank(who);
        registry.setAcceptsReserves(true);
    }

    function _estimateFee(uint8 yrs, bytes4 id) internal pure returns (uint256) {
        uint256 fee = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
        if (LibProquint.isTwin(id)) fee *= TWIN_MULTIPLIER;
        return fee;
    }

    function _ownerByNode(bytes32 node) internal view returns (address) {
        return registry.ownerOfNode(node);
    }

    function _ownerById(bytes4 id) internal view returns (address) {
        return registry.ownerOfId(id);
    }

    function _resolverByNode(bytes32 node) internal view returns (address) {
        return registry.resolverOfNode(node);
    }

    function _resolverById(bytes4 id) internal view returns (address) {
        return registry.resolverOfId(id);
    }

    function _tokenId(bytes4 id) internal pure returns (uint256) {
        return uint256(uint32(LibProquint.normalize(id)));
    }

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
        registrar.commit{value: COMMIT_FEE}(commitment);
        assertTrue(registrar.commitments(commitment) != 0);
    }

    function test_commit_revert_insufficientFee() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientCommitFee.selector);
        registrar.commit(commitment);
    }

    function test_commit_fee_nonRefundable() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        assertEq(alice.balance, balBefore - COMMIT_FEE);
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
        vm.chainId(999);
        assertTrue(registrar.makeCommitment(ID, TEST_SECRET, alice) != before, "chain id is bound");
    }

    function test_commit_revert_duplicate_fresh() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        // Immediate re-commit should fail (not expired yet)
        vm.prank(alice);
        vm.expectRevert(Config.CommitmentExists.selector);
        registrar.commit{value: COMMIT_FEE}(commitment);
    }

    function test_commit_allows_reuse_after_expiry() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MAX_COMMITMENT_AGE + 1);
        // Should succeed now
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
    }

    function test_commit_revert_batchedCommit() public {
        // Two commits bundled in one tx — the tstore guard reverts the second call.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 c1 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 c2 = registrar.makeCommitment(LibProquint.normalize(bytes4(0x00030004)), TEST_SECRET, alice);
        BatchRegistrarCaller batcher = new BatchRegistrarCaller();
        vm.prank(alice);
        vm.expectRevert(Config.BatchedCallDisallowed.selector);
        batcher.commitTwo{value: 2 * COMMIT_FEE}(registrar, c1, c2);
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
        batcher.commitAndRegister{value: COMMIT_FEE + price}(registrar, commitment, input, price);
    }

    // ── Register (primary) ──────────────────────────────────────────

    function test_register() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(tokenId), alice);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.totalSupply(), 1);
        assertEq(registry.primaryOf(alice), tokenId);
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
        assertEq(registry.primaryOf(alice), _tokenId(ID));
    }

    function test_register_afterGraceAndPremium_newOwner() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.balanceOf(alice), 0, "expired token burned on re-registration");
        assertEq(registry.primaryOf(alice), 0, "old owner's primary pointer cleared");
        assertEq(registry.primaryOf(bob), _tokenId(ID));
    }

    function test_register_revert_alreadyHasPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment2);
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
        assertEq(registry.primaryOf(alice), _tokenId(ID2));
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
        registrar.commit{value: COMMIT_FEE}(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);
    }

    function test_register_revert_nullId() public {
        bytes32 input = _makeInput(1, bytes4(0), TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(bytes4(0), TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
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
        registrar.commit{value: COMMIT_FEE}(commitment);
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
        registrar.commit{value: COMMIT_FEE}(commitment);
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
        registrar.commit{value: COMMIT_FEE}(commitment);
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
        registrar.commit{value: COMMIT_FEE}(commitment);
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
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 fee = _estimateFee(1, ID);
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        registrar.register{value: 10 ether}(input);
        assertEq(alice.balance, balBefore - fee, "should refund excess");
    }

    // ── RegisterReserve ─────────────────────────────────────────────

    function test_registerReserve() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.balanceOf(bob), 1);
        assertEq(registry.primaryOf(bob), 0);
    }

    function test_registerReserve_revert_zeroAddress() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, address(0));
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.ZeroAddress.selector);
        registrar.registerReserve{value: 1 ether}(input, address(0));
    }

    /// @dev An unsolicited mint to an address that has not opted in must revert, so a balance
    ///      cannot be filled with junk to exhaust `MAX_IDS`.
    function test_registerReserve_revert_unsolicited() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, bob);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        assertFalse(registry.acceptsReserves(bob));
        vm.prank(alice);
        vm.expectRevert(Config.UnsolicitedReserve.selector);
        registrar.registerReserve{value: 1 ether}(input, bob);
    }

    /// @dev Minting a reserve to yourself never needs consent.
    function test_registerReserve_toSelf_noConsent() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        assertFalse(registry.acceptsReserves(alice));
        vm.prank(alice);
        registrar.registerReserve{value: 1 ether}(input, alice);
        assertEq(registry.ownerOf(_tokenId(ID)), alice);
        assertEq(registry.primaryOf(alice), 0);
    }

    function test_setAcceptsReserves_toggles() public {
        assertFalse(registry.acceptsReserves(bob));
        vm.prank(bob);
        registry.setAcceptsReserves(true);
        assertTrue(registry.acceptsReserves(bob));
        vm.prank(bob);
        registry.setAcceptsReserves(false);
        assertFalse(registry.acceptsReserves(bob));
    }

    // ── Primary (reverse registrar) ─────────────────────────────────

    function test_setPrimary() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(bob);
        registry.setPrimary(ID);
        assertEq(registry.primaryOf(bob), _tokenId(ID));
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
        assertEq(registry.primaryOf(alice), 0);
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

        assertEq(registry.primaryOf(bob), _tokenId(ID));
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

    function test_transferFrom_self() public {
        // A self-transfer moves nothing: no time fee, no balance churn — just clears approval.
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 expiryBefore = registry.expiry(ID);

        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.approve(bob, tokenId);
        vm.prank(alice);
        registry.transferFrom(alice, alice, tokenId);

        assertEq(registry.ownerOf(tokenId), alice);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.expiry(ID), expiryBefore, "no fee on self-transfer");
        assertEq(registry.getApproved(tokenId), address(0));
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

    function test_safeTransferFrom_revert_unsafeRecipient() public {
        ERC721Rejector rejector = new ERC721Rejector();
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        vm.expectRevert(Config.UnsafeRecipient.selector);
        registry.safeTransferFrom(alice, address(rejector), tokenId);
    }

    // ── Reject reserve ──────────────────────────────────────────────

    function test_rejectReserve() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint256 balBefore = bob.balance;
        vm.prank(bob);
        registrar.rejectReserve(ID);

        assertEq(registry.balanceOf(bob), 0);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
        assertEq(bob.balance, balBefore, "no refund");
    }

    function test_rejectReserve_thenReregister_keepsNodeIndex() public {
        // `_idsByNode` is written only on the fresh-mint branch; a burn leaves it set, so a
        // later re-registration (also fresh) must still resolve the node to the new owner.
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = LibProquint.namehash4(ID);
        vm.prank(bob);
        registrar.rejectReserve(ID);
        assertEq(registry.ownerOfNode(node), address(0), "burned record is not live");

        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOfNode(node), alice, "node resolves after re-register");
        assertEq(registry.getNode(ID), node);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_reclaim_keepsNodeIndex() public {
        // Reclaim path takes over a lapsed record; the node entry already exists and is not
        // rewritten. Reading it through the node view must still resolve to the new owner.
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = LibProquint.namehash4(ID);
        uint64 exp = registry.expiry(tokenId);
        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD);

        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOfNode(node), bob, "node resolves after reclaim");
        assertEq(registry.getNode(ID), node);
    }

    function test_rejectReserve_revert_primaryLocked() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(alice);
        vm.expectRevert(Config.PrimaryLocked.selector);
        registrar.rejectReserve(ID);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_rejectReserve_revert_inGrace() public {
        // Burning mid-lifecycle would skip the premium window and allow base-price re-registration.
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + 1);
        vm.prank(bob);
        vm.expectRevert(Config.Expired.selector);
        registrar.rejectReserve(ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
    }

    function test_rejectReserve_revert_inPremium() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + 1);
        vm.prank(bob);
        vm.expectRevert(Config.Expired.selector);
        registrar.rejectReserve(ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
    }

    function test_rejectReserve_whenFree_stillWorks() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        vm.prank(bob);
        registrar.rejectReserve(ID);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
    }

    // ── Clean reserve (permissionless, fully-free only) ─────────────

    /// @dev Anyone may burn a fully-free reserve, releasing the holder's balance slot.
    function test_cleanReserve() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        vm.prank(carol);
        registrar.cleanReserve(ID);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
        assertEq(registry.balanceOf(bob), 0);
        assertEq(registry.totalSupply(), 0);
    }

    /// @dev The freed name is re-registrable immediately.
    function test_cleanReserve_thenReregister() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        vm.prank(carol);
        registrar.cleanReserve(ID);

        _commitAndRegister(carol, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(_tokenId(ID)), carol);
    }

    function test_cleanReserve_revert_active() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(carol);
        vm.expectRevert(Config.Expired.selector);
        registrar.cleanReserve(ID);
    }

    function test_cleanReserve_revert_inGrace() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + 1);
        vm.prank(carol);
        vm.expectRevert(Config.Expired.selector);
        registrar.cleanReserve(ID);
    }

    function test_cleanReserve_revert_primaryLocked() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        vm.prank(carol);
        vm.expectRevert(Config.PrimaryLocked.selector);
        registrar.cleanReserve(ID);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_cleanReserve_revert_notMinted() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(carol);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.cleanReserve(ID);
    }

    // ── Renew ───────────────────────────────────────────────────────

    function test_renew() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 oldExpiry = registry.expiry(ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        registrar.renew{value: 1 ether}(renewInput);
        assertEq(registry.expiry(ID), oldExpiry + REGISTRATION_PERIOD);
    }

    function test_renew_anyoneCanPay() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(carol);
        registrar.renew{value: 1 ether}(renewInput);
        assertEq(registry.ownerOf(_tokenId(ID)), alice, "ownership unchanged");
    }

    function test_renew_revert_notMinted() public {
        // The kernel is the single enforcement point: an unminted name reverts NotMinted.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    function test_renew_revert_pastGrace() public {
        // Past grace the kernel reverts Expired — the Registrar adds no duplicate gate.
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + 1);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        vm.expectRevert(Config.Expired.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    function test_renew_inGrace() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + 1 days);

        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        registrar.renew{value: 1 ether}(renewInput);

        // Renewal extends the existing term rather than granting elapsed grace time for free.
        assertEq(registry.expiry(ID), exp + uint64(REGISTRATION_PERIOD));
    }

    function test_renew_atGraceBoundary_renewStillWorks() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        // Exactly at `expiry + GRACE` the name is still in grace, so `renew` is accepted.
        vm.warp(uint256(exp) + GRACE_PERIOD);

        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        registrar.renew{value: 1 ether}(renewInput);
        assertEq(registry.expiry(ID), exp + uint64(REGISTRATION_PERIOD));
        // Renewal is anchored to the old expiry, so a last-second-of-grace renewal yields only
        // `1 year - GRACE` of forward coverage for a full year's price (ENS-standard).
        assertEq(uint256(registry.expiry(ID)) - block.timestamp, REGISTRATION_PERIOD - uint256(GRACE_PERIOD));
    }

    function test_renew_revert_exceedsMaxYears() public {
        // Register for 11 years
        _commitAndRegister(alice, TEST_ID, 11, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        // Renew 2 more years: ~11y remaining + 2y > 12y cap
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(2), ID));
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.renew{value: 3 ether}(renewInput);
    }

    function test_renew_revert_invalidYears() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(0), ID));
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    // ── Views ───────────────────────────────────────────────────────

    function test_getNode() public view {
        assertEq(registry.getNode(TEST_ID), LibProquint.namehash4(TEST_ID));
    }

    function test_owner_byNodeAndId() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(_ownerById(ID), alice);
        assertEq(_ownerByNode(registry.getNode(ID)), alice);
    }

    function test_recordExists() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertTrue(registry.recordExists(TEST_ID));
        bytes4 other = LibProquint.normalize(bytes4(0x00030004));
        assertFalse(registry.recordExists(other));
    }

    function test_phase_and_available_lifecycle() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Free));
        assertTrue(registry.available(ID));

        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint64 exp = registry.expiry(ID);
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Active));
        assertFalse(registry.available(ID));

        vm.warp(uint256(exp)); // exactly at expiry -> grace
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Grace));

        vm.warp(uint256(exp) + GRACE_PERIOD); // boundary is still grace
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Grace));
        assertFalse(registry.available(ID));

        vm.warp(uint256(exp) + GRACE_PERIOD + 1); // premium
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Premium));
        assertFalse(registry.available(ID));

        vm.warp(uint256(exp) + GRACE_PERIOD + PREMIUM_PERIOD); // premium end -> free
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Free));
        assertTrue(registry.available(ID));
    }

    function test_phase_reservedTombstones() public {
        assertEq(uint8(registry.phase(bytes4(0))), uint8(Registry.Phase.Reserved));
        assertEq(uint8(registry.phase(bytes4(0xffffffff))), uint8(Registry.Phase.Reserved));
        assertFalse(registry.available(bytes4(0)));
        assertFalse(registry.available(bytes4(0xffffffff)));
    }

    function testFuzz_phase_agreesWithViews(uint256 warp) public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(bound(warp, 0, uint256(exp) + GRACE_PERIOD + PREMIUM_PERIOD + 1 days));

        Registry.Phase p = registry.phase(ID);
        bool live = _ownerById(ID) != address(0);
        bool avail = registry.available(ID);

        if (p == Registry.Phase.Active) {
            assertTrue(live);
            assertFalse(avail);
        } else if (p == Registry.Phase.Grace || p == Registry.Phase.Premium) {
            assertFalse(live);
            assertFalse(avail);
        } else if (p == Registry.Phase.Free) {
            assertFalse(live);
            assertTrue(avail);
        } else {
            fail(); // a real id never reads Reserved
        }
    }

    function test_resolver_defaultAndCustom() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = registry.getNode(ID);
        assertEq(_resolverById(ID), address(resolver));
        assertEq(_resolverByNode(node), address(resolver));

        vm.prank(alice);
        registry.setResolverForId(ID, address(0xBEEF));
        assertEq(_resolverById(ID), address(0xBEEF));
        assertEq(_resolverByNode(node), address(0xBEEF));
    }

    function test_setResolver_revert_notOwner() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(bob);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.setResolverForId(LibProquint.normalize(TEST_ID), address(0xBEEF));
    }

    function test_setResolver_revert_expired() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = registry.getNode(ID);
        vm.warp(block.timestamp + uint256(REGISTRATION_PERIOD) + 1);
        vm.prank(alice);
        vm.expectRevert(Config.Expired.selector);
        registry.setResolverForId(ID, address(0xBEEF));
        vm.prank(alice);
        vm.expectRevert(Config.Expired.selector);
        registry.setResolverForNode(node, address(0xBEEF));
    }

    function test_tokenURI() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        string memory uri = registry.tokenURI(tokenId);
        assertGt(bytes(uri).length, 0);
        // Metadata is a JSON data URI (the image inside it is the SVG).
        bytes memory prefix = bytes("data:application/json,");
        bytes memory uriBytes = bytes(uri);
        for (uint256 i; i < prefix.length; ++i) {
            assertEq(uriBytes[i], prefix[i]);
        }
    }

    function test_tokenURI_revert_notMinted() public {
        vm.expectRevert(Config.NotMinted.selector);
        registry.tokenURI(_tokenId(TEST_ID));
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

    function test_isApprovedForAll() public {
        assertFalse(registry.isApprovedForAll(alice, bob));
        vm.prank(alice);
        registry.setApprovalForAll(bob, true);
        assertTrue(registry.isApprovedForAll(alice, bob));
    }

    // ── Premium ─────────────────────────────────────────────────────

    function test_registerPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + GRACE_PERIOD + 1); // start of premium

        // The recipient of a non-self mint must have opted in.
        _acceptReserves(bob);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 aliceBefore = alice.balance;
        uint256 registrarBefore = address(registrar).balance;
        vm.prank(bob);
        registrar.registerPremium{value: 80 ether}(input, bob);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.primaryOf(bob), _tokenId(ID));
        // The reclaim moves the slot: alice's balance is released, supply is unchanged.
        assertEq(registry.balanceOf(alice), 0);
        assertEq(registry.balanceOf(bob), 1);
        assertEq(registry.totalSupply(), 1);
        // No premium split: the full payment accrues to the registrar
        assertEq(alice.balance, aliceBefore, "previous owner receives nothing");
        assertGt(address(registrar).balance, registrarBefore, "registrar keeps the premium");
    }

    function test_registerPremium_revert_stillActive() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        _acceptReserves(bob);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Config.NameNotAvailable.selector);
        registrar.registerPremium{value: 70 ether}(input, bob);
    }

    function test_registerPremium_revert_inGrace_notYetPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        _acceptReserves(bob);

        // Expired but still in grace — premium window hasn't started
        vm.warp(exp + 1 days);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 70 ether}(input, bob);
    }

    function test_registerPremium_revert_atGraceBoundary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        _acceptReserves(bob);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        // Commit just before the boundary so the reveal lands exactly on `expiry + GRACE`.
        vm.warp(uint256(exp) + GRACE_PERIOD - MIN_COMMITMENT_AGE - 1);
        vm.prank(bob);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(uint256(exp) + GRACE_PERIOD);

        // The premium window is half-open — at the exact boundary the name is still in grace.
        vm.prank(bob);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 80 ether}(input, bob);
    }

    function test_registerPremium_revert_afterPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        _acceptReserves(bob);

        // Past grace + premium the name reads as available (expiry == 0) — the premium path no
        // longer applies; a plain `register` is the correct call.
        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        assertEq(registry.expiry(ID), 0);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 70 ether}(input, bob);
    }

    /// @dev An unsolicited premium mint must revert: this path also points the recipient's
    ///      primary at the name, so allowing it would let a payer claim a name — and a reverse
    ///      record — on another address's behalf.
    function test_registerPremium_revert_unsolicited() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        // Track time in a local accumulator: via_ir hoists/CSEs TIMESTAMP reads, so
        // `vm.warp(block.timestamp + x)` twice in one function would rewind.
        uint256 t = uint256(registry.expiry(ID)) + GRACE_PERIOD + 1; // start of premium
        vm.warp(t);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        // carol pays, targeting bob — an unsolicited mint to a third party.
        vm.prank(carol);
        registrar.commit{value: COMMIT_FEE}(commitment);
        t += MIN_COMMITMENT_AGE + 1;
        vm.warp(t);

        assertFalse(registry.acceptsReserves(bob), "bob has not opted in");
        vm.prank(carol);
        vm.expectRevert(Config.UnsolicitedReserve.selector);
        registrar.registerPremium{value: 80 ether}(input, bob);
        // Nothing changed: alice still holds it and bob has no primary.
        assertEq(registry.ownerOf(_tokenId(ID)), alice);
        assertEq(registry.primaryOf(bob), 0);

        // Minting to yourself never needs consent.
        bytes32 selfCommitment = registrar.makeCommitment(ID, secret, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(selfCommitment);
        t += MIN_COMMITMENT_AGE + 1;
        vm.warp(t);
        vm.prank(alice);
        registrar.registerPremium{value: 80 ether}(input, alice);
        assertEq(registry.ownerOf(_tokenId(ID)), alice);
        assertEq(registry.primaryOf(alice), _tokenId(ID));
    }

    // ── Registrar admin ─────────────────────────────────────────────

    function test_withdraw() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint256 collected = address(registrar).balance;
        assertGt(collected, 0, "commit + registration fees accrued");
        uint256 deployerBefore = deployer.balance;
        vm.prank(deployer);
        registrar.withdraw();
        assertEq(address(registrar).balance, 0);
        assertEq(deployer.balance, deployerBefore + collected, "owner receives the fees");
    }

    function test_withdraw_revert_notOwner() public {
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registrar.withdraw();
    }

    function test_setDefaultResolver_revert_notControlOwner() public {
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.setDefaultResolver(alice);
    }

    function test_setTokenURI() public {
        TokenURI gen = new TokenURI();
        vm.prank(deployer);
        registry.setTokenURI(address(gen));
        assertEq(address(registry.tokenURIGenerator()), address(gen));
    }

    function test_setTokenURI_revert_notControlOwner() public {
        TokenURI newGen = new TokenURI();
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.setTokenURI(address(newGen));
    }

    function test_setTokenURI_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Config.ZeroAddress.selector);
        registry.setTokenURI(address(0));
    }
}
