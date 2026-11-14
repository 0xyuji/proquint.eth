---
title: Proquint 4-Byte Human-Readable Identifiers
description: A reversible, pronounceable representation of four-byte identifiers and an optional namehash-format node
status: Draft (local research proposal; not an assigned ERC)
---

# Proquint 4-Byte Human-Readable Identifiers

## Abstract

This draft specifies how a four-byte identifier is represented by a deterministic, lowercase,
eleven-ASCII-byte `CVCVC-CVCVC` proquint label. It specifies the optional ERC-137 **namehash
algorithm** applied to that single label, to assist node-oriented tools. It does **not** specify
registry governance, allocation, token economics, registration, expiry, renewal, pricing, resolver
records, ENS ownership, or an ENS domain. The reference implementation is
`src/utils/LibProquint.sol`; its registry is one possible application of the format.

## Motivation

A compact machine-readable ID is useful as a stable handle independent of a legal name, profile,
wallet display name, or website. A fixed consonant/vowel pattern gives a readable and pronounceable
rendering without requiring a human identity. The label is a pseudonymous *identifier*, not an
authentication credential or a promise of anonymity. One canonical rendering and one deterministic
node allow software to agree on the same ID without depending on a particular registrar.

## Specification

The key words **MUST**, **MUST NOT**, and **SHOULD** are normative for this draft.

### Alphabets and encoding

Let consonants `C = "bdfghjklmnprstvz"` (16 values in this order) and vowels `V = "aiou"`
(4 values in this order). Interpret each two-byte half as an unsigned 16-bit big-endian integer
`x`. Its five output bytes, in order, are:

```
C[x & 15] V[(x >> 4) & 3] C[(x >> 6) & 15]
V[(x >> 10) & 3] C[(x >> 12) & 15]
```

A raw `bytes4` identifier consists of halves `a = id[0:2]` and `b = id[2:4]`.
Implementations **MUST** canonicalize the ID by sorting the halves numerically:
`canonical(id) = min(a,b) || max(a,b)`. The label is `quint(min(a,b)) + "-" +
quint(max(a,b))`, exactly eleven lowercase ASCII bytes. There are no Unicode, whitespace,
case-folding, or multi-label variants of this format. The alphabet and bit allocation follow the
original proquint representation; the **half sorting is specific to this proposal**, not an
inherent property of every proquint encoding.

The reversed-halves raw IDs `a||b` and `b||a` have the **same** canonical ID and label. An
implementation **MUST NOT** claim a one-to-one mapping from *all raw* `bytes4` values to labels:
round trips satisfy `decode(encode(id)) == canonical(id)`, not necessarily `id`. Equal-half IDs
have only one raw representation. The canonical space has `2^16(2^16+1)/2` identifiers.

Decoders **MUST** require the exact 11-byte pattern, lowercase alphabet, and hyphen at byte 5,
and **MUST** reject any invalid byte instead of silently mapping it to a valid letter. Decoders
**MUST** sort the resulting halves; a noncanonical but syntactically valid swapped label decodes
to the canonical ID and re-encodes to the canonical label. Consumers comparing textual identities
**SHOULD** decode and re-encode first.

| Raw bytes4 | Canonical bytes4 | Label |
| --- | --- | --- |
| `0x00000000` | `0x00000000` | `babab-babab` |
| `0xffffffff` | `0xffffffff` | `zuzuz-zuzuz` |
| `0x00010002` | `0x00010002` | `dabab-fabab` |
| `0x00020001` | `0x00010002` | `dabab-fabab` |

The example deployment reserves `0x00000000` and `0xffffffff`; that is a **registry policy**,
not an encoding restriction. Encoders and decoders still handle both.

### Optional node format (ERC-137 algorithm only)

For the canonical **single label** `L`, calculate `labelhash = keccak256(ASCII(L))` and
`node = keccak256(bytes32(0) || labelhash)`. This is the ERC-137 `namehash(L)` algorithm for
one root-level label. Implementations exporting this optional node **MUST** hash the canonical
eleven ASCII bytes, not the raw four bytes, the DNS wire encoding, or a dotted suffix.
`namehash("dabab-fabab.eth")` is a **different** node: it includes the `eth` parent hash.
Do not substitute `keccak256(label)` alone for the node.

`NodeIndex` in this repository can cache `node → canonical ID` for node-oriented clients;
indexing is permissionless and ownership remains a live read from the ID registry. A namehash
node **does not** imply participation in the ENS registry, ENS subdomain ownership, ENS reverse
records, ENSIP-23 Universal Resolver behavior, or compatibility with every ENS wallet. An
external resolver **may** speak ENS-style record *profiles* using this node, but clients must know
which registry/adapter and resolver they are querying. ENSIP-10 `resolve(bytes,bytes)` is an
optional resolver interface, not a claim of ENS wildcard traversal in this ID registry.

## Rationale and alternatives

The namehash algorithm is reused solely as a familiar 32-byte lookup format. ERC-137 separates
name allocation, registry and resolver responsibilities; this draft keeps **format** separate
from all three. The half-order canonicalization reduces ambiguous ID spellings; it also reduces
the canonical namespace relative to all raw four-byte strings. Pricing, time limits, and NFT
ownership are deliberately out of scope so alternate implementations can use the identifier
without inheriting the current research core's economics.

## Security and privacy considerations

The mapping is publicly reversible and the canonical space is small enough to enumerate.
Hashing a label with namehash **does not hide** the ID. A public NFT owner, transfers, resolution
records, and transactions can link a pseudonym to an address. "Pseudonymous" means the format
does not encode a real-world name, **not** that it offers unlinkability. Applications must not
advertise ZK anonymity or private ownership from the encoding alone. External resolvers may
experiment with one-time payment addresses or attestations, with their own trust and metadata
risks; see [`privacy.md`](privacy.md). No ZK requirement is part of this format draft.

## Reference implementation and verification

- `src/utils/LibProquint.sol`: `encode1`, `decode1`, `encode`, `decode`, `normalize`,
  `namehash4` / `hashID`.
- `test/LibProquint.t.sol`: vectors, invalid-character rejection, round trips,
  normalized/swap behavior, namehash comparisons.
- `src/NodeIndex.sol`: optional live-ownership node adapter; **not** a normative component.

## Related specifications (read from canonical sources, 2026-11-14)

- [ERC-137](https://eips.ethereum.org/EIPS/eip-137) (Final): namehash and the distinction
  between registries, resolvers and registrars. This proposal borrows **only** the algorithm.
- [ERC-721](https://eips.ethereum.org/EIPS/eip-721): optional NFT ownership integration, not
  required of a pure ID encoder.
- [ERC-181](https://eips.ethereum.org/EIPS/eip-181): ENS reverse resolution is a separate
  ENS registry workflow, **not** provided by this format.
- [ERC-2304](https://eips.ethereum.org/EIPS/eip-2304): multichain `addr(bytes32,uint256)`
  resolver profile; a resolver may support it, not the identifier format itself.
- [ENSIP-10](https://docs.ens.domains/ensip/10) (Final; formerly
  [ERC-2544](https://eips.ethereum.org/EIPS/eip-2544)): wildcard `resolve(bytes,bytes)`;
  client-side ENS registry traversal is outside this proposal.
- [ENSIP-23](https://docs.ens.domains/ensip/23) (Draft): ENS Universal Resolver entrypoint;
  not the same as a contract merely named `UniversalResolver`.
- [ERC-3668](https://eips.ethereum.org/EIPS/eip-3668): optional CCIP-Read offchain resolution,
  with gateway privacy implications.

This file is a **local draft**, not a published or assigned Ethereum ERC number.
