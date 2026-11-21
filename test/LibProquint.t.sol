// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {LibString} from "solady/utils/LibString.sol";

/// @dev Mock wrapper so forge --gas-report can measure library function gas.
contract LibProquintMock {
    function encode1(bytes2 h) external pure returns (bytes5) {
        return LibProquint.encode1(h);
    }

    function decode1(bytes5 h) external pure returns (bytes2) {
        return LibProquint.decode1(h);
    }

    function encode(bytes4 id) external pure returns (bytes11) {
        return LibProquint.encode(id);
    }

    function decode(bytes11 input) external pure returns (bytes4) {
        return LibProquint.decode(input);
    }

    function normalize(bytes4 id) external pure returns (bytes4) {
        return LibProquint.normalize(id);
    }

    function isTwin(bytes4 id) external pure returns (bool) {
        return LibProquint.isTwin(id);
    }

    function hashID(bytes4 id) external pure returns (bytes11, bytes32) {
        return LibProquint.hashID(id);
    }

    function namehash4(bytes4 id) external pure returns (bytes32) {
        return LibProquint.namehash4(id);
    }

    function namehash(bytes11 label) external pure returns (bytes32) {
        return LibProquint.namehash(label);
    }
}

contract LibProquintTest is Test {
    LibProquintMock mock;

    function setUp() public {
        mock = new LibProquintMock();
    }

    // ── encode1 / decode1 roundtrip ─────────────────────────────────

    function test_encode1_zero() public view {
        assertEq(mock.encode1(bytes2(0x0000)), bytes5("babab"));
    }

    function test_encode1_max() public view {
        assertEq(mock.encode1(bytes2(0xFFFF)), bytes5("zuzuz"));
    }

    function test_decode1_babab() public view {
        assertEq(mock.decode1(bytes5("babab")), bytes2(0x0000));
    }

    function test_decode1_zuzuz() public view {
        assertEq(mock.decode1(bytes5("zuzuz")), bytes2(0xFFFF));
    }

    function test_encode1_decode1_roundtrip() public view {
        bytes2[5] memory vals = [bytes2(0x0000), bytes2(0x00FF), bytes2(0xFF00), bytes2(0xFFFF), bytes2(0x1234)];
        for (uint256 i = 0; i < vals.length; i++) {
            bytes5 encoded = mock.encode1(vals[i]);
            bytes2 decoded = mock.decode1(encoded);
            assertEq(decoded, vals[i], "encode1/decode1 roundtrip failed");
        }
    }

    // ── encode / decode roundtrip (bytes4 → bytes11) ────────────────

    function test_encode_zero() public view {
        assertEq(mock.encode(bytes4(0x00000000)), bytes11("babab-babab"));
    }

    function test_currentLowBitOrder_vectorAndSingleLabelNamehash() public view {
        bytes4 canonical = bytes4(0x00010002);
        bytes11 label = bytes11("dabab-fabab");
        // The original high-bit-first proquint is "babad-babaf"; the current library
        // reverses the bit-group order. See docs/format-compat.md before standardizing.
        assertNotEq(mock.encode(canonical), bytes11("babad-babaf"));
        assertEq(mock.normalize(bytes4(0x00020001)), canonical);
        assertEq(mock.encode(canonical), label);
        assertEq(mock.encode(bytes4(0x00020001)), label);
        assertEq(mock.decode(label), canonical);
        // Independently compute ERC-137's one-label node, not an ENS registry lookup.
        bytes32 expected = keccak256(abi.encodePacked(bytes32(0), keccak256(abi.encodePacked(label))));
        assertEq(mock.namehash4(canonical), expected);
        assertEq(mock.namehash4(bytes4(0x00020001)), expected);
    }

    /// @dev Draft-format edges: twin round trip, reversed-label decode, and the
    ///      non-normalizing `namehash(bytes11)` hazard. The library (low-bit-first) renders
    ///      `0x23456789` as `jataf-navik`; the original-order draft renders it `fataj-kivan`.
    function test_draftEdges_vectorsTwinsAndReversedLabelHash() public view {
        assertEq(mock.encode(bytes4(0x23456789)), bytes11("jataf-navik"));
        bytes4 twin = bytes4(0xdeaddead);
        assertEq(mock.decode(mock.encode(twin)), twin);
        assertEq(mock.decode(bytes11("fabab-dabab")), bytes4(0x00010002));
        assertNotEq(mock.namehash(bytes11("fabab-dabab")), mock.namehash4(bytes4(0x00010002)));
    }

    function test_encode_decode_roundtrip_basic() public view {
        bytes4 norm = mock.normalize(bytes4(0x12345678));
        bytes11 encoded = mock.encode(norm);
        bytes4 decoded = mock.decode(encoded);
        assertEq(decoded, norm, "encode/decode roundtrip failed");
    }

    function test_decode_rejects_bad_separator() public {
        bytes11 bad = bytes11("babab_babab");
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode(bad);
    }

    function test_decode_rejects_invalid_character() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode(bytes11("cabac-babab"));
    }

    function test_decode1_rejects_invalid_character() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode1(bytes5("bebab"));
    }

    /// @dev A vowel at a consonant position must not alias to consonant index 0 (`b`).
    function test_decode1_rejects_vowel_at_consonant() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode1(bytes5("aabab"));
    }

    /// @dev `-` is in the alphabet but only valid at the separator position.
    function test_decode1_rejects_separator_at_consonant() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode1(bytes5("-abab"));
    }

    function test_decode_rejects_vowel_at_consonant() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode(bytes11("-abab-babab"));
    }

    function test_decode_rejects_nonAscii() public {
        // 0x80 in the first consonant position; high bit set must not alias a lookup slot.
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode(bytes11(0x80616261622d6261626162));
    }

    function test_decode1_rejects_nonAscii() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode1(bytes5(0x8061626162));
    }

    function test_decode_rejects_uppercase() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode(bytes11("BABAB-BABAB"));
    }

    function test_decode_rejects_digit() public {
        vm.expectRevert(LibProquint.InvalidCharacter.selector);
        mock.decode(bytes11("1abab-babab"));
    }

    /// @dev The hardcoded masks must equal Solady's generated allowed-lookups for the alphabets.
    function test_masks_match_generatedLookups() public pure {
        assertEq(
            uint256(LibProquint.CONSONANT_MASK),
            uint256(LibString.to7BitASCIIAllowedLookup("bdfghjklmnprstvz")),
            "consonant mask drift"
        );
        assertEq(
            uint256(LibProquint.VOWEL_MASK), uint256(LibString.to7BitASCIIAllowedLookup("aiou")), "vowel mask drift"
        );
    }

    /// @dev Exhaustively cross-check the assembly validators at every byte position.
    ///      This pins all 128 ASCII and 128 non-ASCII candidates independently of the masks.
    function test_decodeValidators_exhaustivePositionBytes() public {
        bytes memory consonants = "bdfghjklmnprstvz";
        bytes memory vowels = "aiou";

        for (uint256 pos; pos < 11; ++pos) {
            for (uint256 value; value < 256; ++value) {
                uint256 shift = (10 - pos) * 8;
                bytes11 candidate = bytes11(
                    (uint88(bytes11("babab-babab")) & ~(uint88(0xff) << uint88(shift)))
                        | (uint88(value) << uint88(shift))
                );
                bool valid = pos == 5
                    ? value == uint8(bytes1("-"))
                    : _contains(pos == 1 || pos == 3 || pos == 7 || pos == 9 ? vowels : consonants, candidate[pos]);
                if (!valid) vm.expectRevert(LibProquint.InvalidCharacter.selector);
                mock.decode(candidate);
            }
        }

        for (uint256 pos; pos < 5; ++pos) {
            for (uint256 value; value < 256; ++value) {
                uint256 shift = (4 - pos) * 8;
                bytes5 candidate = bytes5(
                    (uint40(bytes5("babab")) & ~(uint40(0xff) << uint40(shift))) | (uint40(value) << uint40(shift))
                );
                bool valid = _contains(pos == 1 || pos == 3 ? vowels : consonants, candidate[pos]);
                if (!valid) vm.expectRevert(LibProquint.InvalidCharacter.selector);
                mock.decode1(candidate);
            }
        }
    }

    function _contains(bytes memory alphabet, bytes1 candidate) private pure returns (bool) {
        for (uint256 i; i < alphabet.length; ++i) {
            if (alphabet[i] == candidate) return true;
        }
        return false;
    }

    function test_encode_normalizes_halves() public view {
        bytes11 enc1 = mock.encode(bytes4(0xFFFF0000));
        bytes11 enc2 = mock.encode(bytes4(0x0000FFFF));
        assertEq(enc1, enc2, "encode should normalize half order");
    }

    function testFuzz_encode_decode_roundtrip(bytes4 id) public view {
        bytes4 norm = mock.normalize(id);
        bytes11 encoded = mock.encode(norm);
        bytes4 decoded = mock.decode(encoded);
        assertEq(decoded, norm);
    }

    // ── normalize ───────────────────────────────────────────────────

    function test_normalize_already_sorted() public view {
        assertEq(mock.normalize(bytes4(0x00010002)), bytes4(0x00010002));
    }

    function test_normalize_swaps() public view {
        assertEq(mock.normalize(bytes4(0x00020001)), bytes4(0x00010002));
    }

    function test_normalize_equal_halves() public view {
        assertEq(mock.normalize(bytes4(0x00010001)), bytes4(0x00010001));
    }

    function test_normalize_idempotent() public view {
        bytes4 norm1 = mock.normalize(bytes4(0xABCD1234));
        bytes4 norm2 = mock.normalize(norm1);
        assertEq(norm1, norm2, "normalize should be idempotent");
    }

    function testFuzz_normalize_idempotent(bytes4 id) public view {
        bytes4 norm1 = mock.normalize(id);
        bytes4 norm2 = mock.normalize(norm1);
        assertEq(norm1, norm2);
    }

    function testFuzz_normalize_commutative(bytes2 a, bytes2 b) public view {
        bytes4 id1 = bytes4(abi.encodePacked(a, b));
        bytes4 id2 = bytes4(abi.encodePacked(b, a));
        assertEq(mock.normalize(id1), mock.normalize(id2));
    }

    // ── isTwin ─────────────────────────────────────────────────

    function test_isTwin_true() public view {
        assertTrue(mock.isTwin(bytes4(0x01020102)));
    }

    function test_isTwin_zero() public view {
        assertTrue(mock.isTwin(bytes4(0x00000000)));
    }

    function test_isTwin_false() public view {
        assertFalse(mock.isTwin(bytes4(0x01020304)));
    }

    function test_isTwin_half_match() public view {
        assertFalse(mock.isTwin(bytes4(0x01030201)));
    }

    // ── namehash / hashID ───────────────────────────────────────────

    /// @dev For twins the two arrangements coincide, so the raw-hash hazard disappears:
    ///      hashing the encoded label directly equals the canonical node.
    function test_twinLabelHashEqualsCanonicalNode() public view {
        bytes4 twin = bytes4(0xdeaddead);
        assertEq(mock.namehash(mock.encode(twin)), mock.namehash4(twin));
    }

    function test_namehash4_deterministic() public view {
        bytes32 h1 = mock.namehash4(bytes4(0x12345678));
        bytes32 h2 = mock.namehash4(bytes4(0x12345678));
        assertEq(h1, h2);
        assertTrue(h1 != bytes32(0));
    }

    function test_namehash4_normalizes() public view {
        assertEq(mock.namehash4(bytes4(0xFFFF0000)), mock.namehash4(bytes4(0x0000FFFF)));
    }

    function test_hashID_matches_namehash4() public view {
        (, bytes32 node) = mock.hashID(bytes4(0x12345678));
        bytes32 nh = mock.namehash4(bytes4(0x12345678));
        assertEq(node, nh);
    }

    function test_hashID_returns_label() public view {
        (bytes11 label, bytes32 node) = mock.hashID(bytes4(0x12345678));
        bytes11 encoded = mock.encode(mock.normalize(bytes4(0x12345678)));
        assertEq(label, encoded);
        assertTrue(node != bytes32(0));
    }

    function test_namehash_from_label() public view {
        bytes4 norm = mock.normalize(bytes4(0x12345678));
        bytes11 label = mock.encode(norm);
        bytes32 nh1 = mock.namehash(label);
        bytes32 nh2 = mock.namehash4(bytes4(0x12345678));
        assertEq(nh1, nh2);
    }

    function test_namehash_is_ens_style() public view {
        bytes4 norm = mock.normalize(bytes4(0x12345678));
        bytes11 label = mock.encode(norm);
        bytes32 labelhash = keccak256(abi.encodePacked(label));
        bytes32 expected = keccak256(abi.encodePacked(bytes32(0), labelhash));
        assertEq(mock.namehash4(bytes4(0x12345678)), expected);
    }

    function testFuzz_different_ids_different_hashes(bytes4 a, bytes4 b) public view {
        bytes4 na = mock.normalize(a);
        bytes4 nb = mock.normalize(b);
        vm.assume(na != nb);
        assertTrue(mock.namehash4(a) != mock.namehash4(b));
    }
}
