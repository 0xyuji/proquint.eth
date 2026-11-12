# Spec — Utils (`src/utils/`)

## `LibProquint` (`src/utils/LibProquint.sol`)

Pure encode/decode/normalize/namehash for proquint IDs. Assembly-optimized.

### Alphabets

- Consonants: `b d f g h j k l m n p r s t v z` (16)
- Vowels: `a i o u` (4)
- Separator: `-`
- Label shape: `CVCVC-CVCVC` (11 bytes), e.g. `babab-dabab`.

Role masks (128-bit allowed-char lookups, asserted against
`LibString.to7BitASCIIAllowedLookup` in tests):

- `CONSONANT_MASK` = `0x045d7dd4000000000000000000000000`
- `VOWEL_MASK` = `0x00208202000000000000000000000000`
- `ALPHABET_MASK` = `CONSONANT_MASK | VOWEL_MASK | (1 << 0x2d)`

### API

| Function | Behaviour |
| --- | --- |
| `encode1(bytes2) → bytes5` | encode a 2-byte half into a 5-char quint |
| `encode(bytes4) → bytes11` | normalize (smaller half first) then encode `quint-quint` |
| `decode1(bytes5) → bytes2` | validate + decode a quint |
| `decode(bytes11) → bytes4` | validate + decode a label, normalizing halves |
| `isTwin(bytes4) → bool` | halves equal (byte-reversed) |
| `normalize(bytes4) → bytes4` | smaller 2-byte half first (canonical form) |
| `hashID(bytes4) → (bytes11, bytes32)` | encode + ENS-style namehash |
| `namehash4(bytes4) → bytes32` | encode (normalized) + `keccak256(0x00…00 ‖ keccak256(label))` |
| `namehash(bytes11) → bytes32` | namehash from a pre-encoded label |

### Validation

Every position is checked against its role mask — invalid/non-ASCII/uppercase/digit input, and a
vowel or `-` at a consonant position, revert `InvalidCharacter` (no silent aliasing to consonant
index 0). Errors: `TokenIdOverflow`, `InvalidCharacter`.

### Canonicalization

`normalize` orders the halves so `encode(normalize(id))` is stable and `dabab-babab` and
`babab-dabab` map to the same token. `hashID`/`namehash4`/`decode` all normalize.

---

## `TokenURI` (`src/utils/TokenURI.sol`)

On-chain ERC-721 metadata + SVG. `tokenURI(uint256 tokenId, address owner) → string`:

- Normalizes the ID, builds the `quint-quint` name and hex ID.
- Renders a `Blockies` identicon for `owner`.
- Returns a `data:application/json` URI embedding a base64 `data:image/svg+xml` image with
  attributes: Name, ID, Symmetric (`isTwin`), First Name, Last Name.

Replaced by the owner via `Proquint.setTokenURI`.

---

## `Blockies` (`src/utils/Blockies.sol`)

Deterministic address → identicon. `generate(address) → (string svg, string bgColor)`.
Uses a seeded xorshift (`_rand`) to pick 3 colors and a pixel grid, then emits SVG `<rect>`s.
Pure/view; no external calls.
