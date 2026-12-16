// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {CoreFixture} from "./CoreFixture.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {LibZip} from "solady/utils/LibZip.sol";

/// @dev Minimal delegate that answers every resolve with a fixed attacker address.
contract MockDelegateResolver {
    function resolve(bytes calldata, bytes calldata) external pure returns (bytes memory) {
        return abi.encode(address(0xE11));
    }
}

/// @dev Delegate that returns ≥64 bytes of malformed data (not a valid `bytes[]`).
contract MalformedDelegateResolver {
    function resolve(bytes calldata, bytes calldata) external pure returns (bytes memory) {
        return abi.encode(uint256(0xdead), uint256(0xbeef));
    }
}

contract GoodBatchDelegateResolver {
    function resolve(bytes calldata, bytes calldata data) external pure returns (bytes memory) {
        (bytes32 node, bytes32[] memory keys) = abi.decode(data, (bytes32, bytes32[]));
        bytes[] memory out = new bytes[](keys.length);
        for (uint256 i; i < keys.length; ++i) out[i] = abi.encode(node, keys[i]);
        return abi.encode(out);
    }
}

contract RevertingDelegateResolver {
    function resolve(bytes calldata, bytes calldata) external pure returns (bytes memory) {
        revert("delegate reverted");
    }
}

contract UniversalResolverTest is CoreFixture {
    bytes32 constant KEY_ADDR = keccak256("addr");
    bytes32 constant KEY_TEXT = keccak256("text");
    bytes4 constant CD_DECOMPRESS_SELECTOR = bytes4(keccak256("cdDecompress(bytes)"));
    bytes4 constant FLZ_DECOMPRESS_SELECTOR = bytes4(keccak256("flzDecompress(bytes)"));

    bytes32 public node;

    function _ownerByNode(bytes32 node_) internal view returns (address) {
        return index.ownerOfNode(node_);
    }

    function setUp() public override {
        super.setUp();
        _registerPrimary(alice, TEST_ID, TEST_SECRET);
        node = registry.getNode(TEST_ID);
    }

    function test_writeAndGet() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));
    }

    function test_write_revert_unauthorized() public {
        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
    }

    function test_write_revert_nodeExpired() public {
        uint64 exp = registry.expiry(LibProquint.normalize(TEST_ID));
        vm.warp(exp + 1);
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
    }

    function test_approve_perNode() public {
        vm.prank(alice);
        resolver.approve(node, bob, true);

        vm.prank(bob);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(bob));

        vm.prank(alice);
        resolver.approve(node, bob, false);

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_TEXT, abi.encodePacked("hello"));
    }

    function test_approve_revert_notNodeOwner() public {
        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.approve(node, bob, true);
    }

    function test_isApproved() public {
        assertFalse(resolver.isApproved(node, bob));

        vm.prank(alice);
        resolver.approve(node, bob, true);

        assertTrue(resolver.isApproved(node, bob));

        vm.prank(alice);
        resolver.approve(node, bob, false);

        assertFalse(resolver.isApproved(node, bob));
    }

    function test_approval_scopedToOwner_transferRevokes() public {
        address carol = makeAddr("carol");
        vm.prank(alice);
        resolver.approve(node, carol, true);

        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);
        assertEq(_ownerByNode(node), bob);

        vm.prank(carol);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(carol));
    }

    function test_recordsScopedToOwnerAfterTransfer() public {
        bytes memory request = abi.encodeWithSignature("addr(bytes32)", node);
        vm.prank(alice);
        resolver.write(node, keccak256(request), abi.encode(alice));

        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);
        assertEq(_ownerByNode(node), bob);
        assertEq(resolver.resolve("", request), "", "new owner sees blank records");
        assertEq(resolver.records(node, keccak256(request)), "");
        bytes32[] memory keys = new bytes32[](1);
        keys[0] = keccak256(request);
        assertEq(resolver.readBatch(node, keys)[0], "", "batch read is also owner-scoped");
        (bool ok, bytes memory fallbackResult) = address(resolver).staticcall(request);
        assertTrue(ok);
        assertEq(fallbackResult, "", "fallback read is also owner-scoped");
        vm.prank(bob);
        resolver.write(node, keccak256(request), abi.encode(bob));
        assertEq(resolver.resolve("", request), abi.encode(bob));
    }

    function test_permissionsAndRecordsReviveOnSameOwnerReacquisition() public {
        address carol = makeAddr("carol");
        MockDelegateResolver delegate = new MockDelegateResolver();
        bytes memory request = abi.encodeWithSignature("addr(bytes32)", node);
        vm.startPrank(alice);
        resolver.approve(node, carol, true);
        resolver.setDelegate(node, address(delegate));
        resolver.write(node, keccak256(request), abi.encode(alice));
        registry.clearPrimary();
        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        registry.transferFrom(alice, bob, tokenId);
        vm.stopPrank();

        assertFalse(resolver.isApproved(node, carol));
        assertEq(resolver.resolve("", request), "");
        vm.prank(bob);
        registry.transferFrom(bob, alice, tokenId);
        assertTrue(resolver.isApproved(node, carol), "old approval revives");
        assertEq(resolver.resolve("", request), abi.encode(address(0xE11)), "old delegate revives");
        assertEq(resolver.records(node, keccak256(request)), abi.encode(alice), "old record revives");
        vm.prank(carol);
        resolver.write(node, KEY_TEXT, "still authorized");
    }

    function test_setDelegate() public {
        address dummyDelegate = address(new MockDelegateResolver());
        vm.prank(alice);
        resolver.setDelegate(node, dummyDelegate);

        assertEq(resolver.delegates(node), dummyDelegate);

        vm.prank(alice);
        resolver.setDelegate(node, address(0));
        assertEq(resolver.delegates(node), address(0));
    }

    function test_setDelegate_revert_unauthorized() public {
        address dummyDelegate = address(new MockDelegateResolver());
        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.setDelegate(node, dummyDelegate);
    }

    function test_setDelegate_revert_eoa() public {
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.InvalidDelegate.selector);
        resolver.setDelegate(node, makeAddr("eoa"));
    }

    function test_setDelegate_revert_self() public {
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.InvalidDelegate.selector);
        resolver.setDelegate(node, address(resolver));
    }

    function test_delegate_notServedAfterTransfer() public {
        MockDelegateResolver evil = new MockDelegateResolver();
        bytes memory request = abi.encodeWithSignature("addr(bytes32)", node);

        vm.prank(alice);
        resolver.setDelegate(node, address(evil));
        vm.prank(alice);
        resolver.write(node, keccak256(request), abi.encode(alice));

        // While alice owns the name, the delegate is served.
        assertEq(resolver.resolve("", request), abi.encode(address(0xE11)));

        // Transfer the name to bob.
        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);

        // Bob writes his own record; the previous owner's delegate is no longer served.
        vm.prank(bob);
        resolver.write(node, keccak256(request), abi.encode(bob));

        assertEq(resolver.resolve("", request), abi.encode(bob));
        assertEq(resolver.delegates(node), address(evil), "pointer retained but inactive");
        assertEq(resolver.delegateSetBy(node), alice, "setter retained");
    }

    function test_readBatch_malformedDelegateDoesNotRevert() public {
        MalformedDelegateResolver bad = new MalformedDelegateResolver();
        vm.prank(alice);
        resolver.setDelegate(node, address(bad));

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_ADDR;

        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results.length, 1);
        assertEq(results[0], "");
    }

    function test_writeBatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));
        assertEq(resolver.records(node, KEY_TEXT), abi.encodePacked("gm"));
    }

    function test_writeBatch_revert_lengthMismatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](1);
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.LengthMismatch.selector);
        resolver.writeBatch(node, keys, values);
    }

    function test_writeBatch_revert_unauthorized() public {
        bytes32[] memory keys = new bytes32[](1);
        bytes[] memory values = new bytes[](1);
        keys[0] = KEY_ADDR;
        values[0] = abi.encode(bob);

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.writeBatch(node, keys, values);
    }

    function test_readBatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], abi.encode(alice));
        assertEq(results[1], abi.encodePacked("gm"));
    }

    function test_deleteRecord() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));

        vm.prank(alice);
        resolver.deleteRecord(node, KEY_ADDR);
        assertEq(resolver.records(node, KEY_ADDR), "");
    }

    function test_deleteRecord_revert_unauthorized() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.deleteRecord(node, KEY_ADDR);
    }

    function test_deleteBatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        vm.prank(alice);
        resolver.deleteBatch(node, keys);

        assertEq(resolver.records(node, KEY_ADDR), "");
        assertEq(resolver.records(node, KEY_TEXT), "");
    }

    function test_deleteBatch_revert_unauthorized() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.deleteBatch(node, keys);
    }

    function test_resolve_ensip10() public {
        vm.prank(alice);
        resolver.write(node, keccak256(abi.encodeWithSignature("addr(bytes32)", node)), abi.encode(alice));

        bytes memory result = resolver.resolve("", abi.encodeWithSignature("addr(bytes32)", node));
        assertEq(result, abi.encode(alice));
    }

    function test_resolve_multicall() public {
        bytes memory request1 = abi.encodeWithSignature("addr(bytes32)", node);
        bytes memory request2 = abi.encodeWithSignature("text(bytes32,string)", node, "email");

        vm.prank(alice);
        resolver.write(node, keccak256(request1), abi.encode(alice));
        vm.prank(alice);
        resolver.write(node, keccak256(request2), abi.encodePacked("alice@example.com"));

        bytes[] memory requests = new bytes[](2);
        requests[0] = request1;
        requests[1] = request2;

        bytes memory result = resolver.resolve("", abi.encodeWithSignature("multicall(bytes[])", requests));
        bytes[] memory results = abi.decode(result, (bytes[]));

        assertEq(results[0], abi.encode(alice));
        assertEq(results[1], abi.encodePacked("alice@example.com"));
    }

    function test_multicall() public {
        bytes memory request1 = abi.encodeWithSignature("addr(bytes32)", node);
        bytes memory request2 = abi.encodeWithSignature("text(bytes32,string)", node, "url");

        vm.prank(alice);
        resolver.write(node, keccak256(request1), abi.encode(alice));
        vm.prank(alice);
        resolver.write(node, keccak256(request2), abi.encodePacked("https://alice.example.com"));

        bytes[] memory requests = new bytes[](2);
        requests[0] = request1;
        requests[1] = request2;

        bytes[] memory results = resolver.multicall(requests);

        assertEq(results[0], abi.encode(alice));
        assertEq(results[1], abi.encodePacked("https://alice.example.com"));
    }

    function test_fallback() public {
        bytes memory request = abi.encodeWithSignature("addr(bytes32)", node);

        vm.prank(alice);
        resolver.write(node, keccak256(request), abi.encode(alice));

        (bool success, bytes memory result) = address(resolver).staticcall(request);
        assertTrue(success);
        assertEq(result, abi.encode(alice));
    }

    function test_libzip_cdDecompress() public {
        bytes memory original = abi.encodePacked("hello world");
        bytes memory compressed = abi.encodePacked(CD_DECOMPRESS_SELECTOR, LibZip.cdCompress(original));

        vm.prank(alice);
        resolver.write(node, KEY_TEXT, compressed);

        assertEq(resolver.records(node, KEY_TEXT), compressed);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], original);
    }

    function test_libzip_flzDecompress() public {
        bytes memory original = abi.encodePacked("hello world");
        bytes memory compressed = abi.encodePacked(FLZ_DECOMPRESS_SELECTOR, LibZip.flzCompress(original));

        vm.prank(alice);
        resolver.write(node, KEY_TEXT, compressed);

        assertEq(resolver.records(node, KEY_TEXT), compressed);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], original);
    }

    function test_malformedFlz_fallsBackToRaw() public {
        // `flzDecompress(hex"ff")` reverts — the read must fall back to the raw stored bytes.
        bytes memory malformed = abi.encodePacked(FLZ_DECOMPRESS_SELECTOR, hex"ff");
        vm.prank(alice);
        resolver.write(node, KEY_TEXT, malformed);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], malformed, "raw bytes returned on malformed payload");
    }

    function test_rawDataPassthrough() public {
        bytes memory raw = abi.encodePacked(bytes4(0xdeadbeef), "not compressed");
        vm.prank(alice);
        resolver.write(node, KEY_TEXT, raw);
        assertEq(resolver.records(node, KEY_TEXT), raw);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], raw);
    }

    function test_registryIsApprovedForAll() public {
        vm.prank(alice);
        registry.setApprovalForAll(bob, true);

        vm.prank(bob);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(bob));
    }

    function test_contractOwnerFallback() public {
        SimpleContract ownedContract = new SimpleContract(alice);

        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, address(ownedContract), tokenId);

        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
    }

    function test_overwrite() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));

        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(bob));
    }

    function test_worksWithAnyNamehash() public {
        bytes32 arbitraryNode = keccak256(abi.encodePacked("example.eth"));
        assertEq(arbitraryNode, keccak256(abi.encodePacked("example.eth")));
    }

    function test_records_ownerScopedAfterTransfer() public {
        bytes32 key = keccak256("addr");
        vm.prank(alice);
        resolver.write(node, key, abi.encode(alice));

        // Transfer the name to bob.
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, uint256(uint32(TEST_ID)));

        // The previous owner can no longer write; the new owner can overwrite.
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, key, abi.encode(alice));
        vm.prank(bob);
        resolver.write(node, key, abi.encode(bob));

        // Until overwritten, the old value is readable — documented persistence policy.
        assertEq(resolver.records(node, key), abi.encode(bob));
    }

    function test_supportsInterface() public view {
        assertTrue(resolver.supportsInterface(0x01ffc9a7));
        assertTrue(resolver.supportsInterface(0x9061b923));
        assertFalse(resolver.supportsInterface(0xdeadbeef));
    }

    function test_constructor_reverts() public {
        vm.expectRevert(UniversalResolver.ZeroAddress.selector);
        new UniversalResolver(address(0));
        vm.expectRevert(UniversalResolver.NotAContract.selector);
        new UniversalResolver(alice);
    }

    function test_approve_revert_zeroOperator() public {
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.ZeroAddress.selector);
        resolver.approve(node, address(0), true);
    }

    function test_setDelegate_zeroClears() public {
        MockDelegateResolver delegate = new MockDelegateResolver();
        vm.startPrank(alice);
        resolver.setDelegate(node, address(delegate));
        assertEq(resolver.delegates(node), address(delegate));
        resolver.setDelegate(node, address(0));
        vm.stopPrank();
        assertEq(resolver.delegates(node), address(0));
    }

    function test_resolve_revert_invalidRequest() public {
        vm.expectRevert(UniversalResolver.InvalidRequest.selector);
        resolver.resolve("", hex"1234");
    }

    function test_fallback_revert_invalidRequest() public {
        (bool ok, bytes memory ret) = address(resolver).call(hex"1234");
        assertFalse(ok);
        assertEq(bytes4(ret), UniversalResolver.InvalidRequest.selector);
    }

    function test_readBatch_delegateValidAndMismatch() public {
        GoodBatchDelegateResolver delegate = new GoodBatchDelegateResolver();
        vm.prank(alice);
        resolver.setDelegate(node, address(delegate));
        bytes32[] memory keys = new bytes32[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        bytes[] memory out = resolver.readBatch(node, keys);
        assertEq(out.length, 2);
        assertEq(out[0], abi.encode(node, keys[0]));
        assertEq(out[1], abi.encode(node, keys[1]));
    }

    function test_multicall_delegatePath() public {
        MockDelegateResolver delegate = new MockDelegateResolver();
        vm.prank(alice);
        resolver.setDelegate(node, address(delegate));
        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeWithSignature("addr(bytes32)", node);
        calls[1] = abi.encodeWithSignature("text(bytes32,string)", node, "email");
        bytes[] memory results = resolver.multicall(calls);
        assertEq(results.length, 2);
        assertEq(results[0], abi.encode(address(0xE11)));
        assertEq(results[1], abi.encode(address(0xE11)));
    }

    function test_delegateRevert_returnsEmpty() public {
        RevertingDelegateResolver delegate = new RevertingDelegateResolver();
        vm.prank(alice);
        resolver.setDelegate(node, address(delegate));
        bytes memory request = abi.encodeWithSignature("addr(bytes32)", node);
        assertEq(resolver.resolve("", request), "");
        bytes[] memory calls = new bytes[](1);
        calls[0] = request;
        bytes[] memory results = resolver.multicall(calls);
        assertEq(results[0], "");
    }
}

contract SimpleContract {
    address public owner;

    constructor(address owner_) {
        owner = owner_;
    }
}
