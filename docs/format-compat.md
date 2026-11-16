# Research note: original proquint vs current core labels

[`ERC.md`](ERC.md) is a **proposed original-proquint-compatible profile**
for canonical four-byte namespace IDs. Its optional namehash node
is a separate 32-byte compatibility value, not the ID.
`src/utils/LibProquint.sol` currently has a *different* bit-group order.
Do not claim the deployed-format library conforms to the draft.

The original 2009 [Wilkerson proposal](https://arxiv.org/html/0901.4016)
and the later [IETF Internet-Draft, revision 11](https://www.ietf.org/archive/id/draft-rayner-proquint-11.txt)
use the first consonant for bits **15..12**, then vowel **11..10**,
consonant **9..6**, vowel **5..4**, consonant **3..0**. Both use
`bdfghjklmnprstvz` and `aiou`.

The repository's `LibProquint.encode1` instead uses the first consonant
for bits **3..0**, then vowel **5..4**, consonant **9..6**, vowel
**11..10**, consonant **15..12**. `decode1` is the inverse of this
implementation, so its tests pass without detecting the interoperability
gap. Its `encode`/`decode` also sort the two words, an additional
application-specific normalization not prescribed by the original format.

| Canonical bytes4 | Original-compatible `docs/ERC.md` | Current `LibProquint` |
| --- | --- | --- |
| `0x00000000` | `babab-babab` | `babab-babab` |
| `0x00010002` | `babad-babaf` | `dabab-fabab` |
| `0xffffffff` | `zuzuz-zuzuz` | `zuzuz-zuzuz` |

For differing words, swapped raw input still maps to the same sorted
canonical ID in **both** cases. The same canonical ID can therefore
produce **different labels and ERC-137 nodes** under the two bit orders.
Changing `LibProquint` is not a cosmetic refactor: it changes displayed
token metadata, lookup keys, resolver records, `NodeIndex` mappings, and
any integrations using a label or node. Hashing the original-format
label would not resolve records already keyed by the current-format node.

**Deliberate policy deltas from IETF draft-11** — no implementation can conform to both:
this profile is lowercase-only, exactly 11 octets, tolerates no interior hyphens beyond the
separator, and has no odd-length padding signal; draft-11 mandates case-insensitive decoding,
interior-hyphen tolerance, and trailing-hyphen padding. Any "conforms to proquint" claim must
state which document it means.

**Unresolved R&D decision:** either align the library and all tests/
adapters/records to the original format *before any deployment*, or
explicitly version the existing representation as a distinct
low-bit-first proquint-derived scheme and change the draft accordingly.
Do not change the core encoding or publish a conformance claim without
an independent vector suite and an integration impact review. No
deployment or migration is being proposed here.

## Source rights and submission gate

- [EIP-1](https://eips.ethereum.org/EIPS/eip-1) requires EIP/ERC submissions
  to waive copyright and related rights via CC0. This local draft is not a
  submitted ERC, and no CC0 waiver is asserted for it here.
- Wilkerson's [2009 paper](https://arxiv.org/html/0901.4016) has a copyright
  notice. The arXiv page is labeled **0901.4016v2** (arXiv submission revision),
  while the manuscript itself says **version 1.0**; these are distinct version
  labels, not two competing proquint standards. Its
  [source repository license](https://github.com/dsw/proquint/blob/master/License.txt)
  permits redistribution of **software** subject to notice conditions;
  that is not a CC0 grant for the paper. The
  [arXiv distribution license](https://arxiv.org/licenses/nonexclusive-distrib/1.0/license.html)
  grants distribution rights to arXiv, not relicensing rights to us.
- The [2025 IETF Internet-Draft, revision 11](https://www.ietf.org/archive/id/draft-rayner-proquint-11.txt)
  carries IETF Trust notices; its [legal provisions](https://trustee.ietf.org/documents/trust-legal-provisions/tlp-5/)
  do not constitute a blanket CC0 waiver for adapted draft prose.
- The proposal states bit assignments, character indices and formulas in
  independently written text; its application-specific word sorting and
  example `0x23456789` are not copied from the IETF draft's test vectors.
  Factual mappings and references are attributed, not presented as a new
  invention or as permission to republish source prose.

**Before a CC0 ERC submission:** have the proposed authors review
provenance and rights for every piece of contributed wording and any
third-party material; replace or obtain permission for material that
cannot be waived. Then follow EIP-1's formatting, reference-link and
copyright-waiver requirements. This is a research check, not legal advice
or a clearance determination.
