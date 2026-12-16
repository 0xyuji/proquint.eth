---
title: Proquint Names for Four-Byte IDs
description: Canonical pronounceable labels and namehash-format nodes for four-byte identifiers
status: Local research draft, not an assigned ERC
---

# Abstract

This proposal specifies a canonical `bytes4` identifier and its `CVCVC-CVCVC`
proquint label. The identifier comprises two 16-bit words ordered by
value; each word is encoded using the original proquint alphabet and
bit layout. The specification also defines an optional ERC-137
single-label namehash derivation, yielding a `bytes32` node from the
canonical label.

# Motivation

Zooko's triangle frames the tradeoffs among human-meaningful, secure
and decentralized names. A name service nevertheless needs an
interoperable way to present identifiers to people and to address
records in software. Domain hierarchies and account addresses serve
different purposes; neither defines a pronounceable representation of
a compact namespace ID.

Without common rules for word order, character positions and bit
layout, the same four bytes can acquire different labels or namehash
nodes across implementations. This proposal fixes those rules for a
canonical `bytes4` ID. The label supports reading, speaking and
transcribing an ID; the optional node supports namehash-indexed
records. Allocation, resolution and any hierarchy beneath the ID
remain independently specifiable.

# Specification

The key words **MUST**, **MUST NOT**, **SHOULD**, and **MAY** in this
section are to be interpreted as described in
[RFC 2119](https://www.rfc-editor.org/rfc/rfc2119) and
[RFC 8174](https://www.rfc-editor.org/rfc/rfc8174) when in all capitals.
One octet is eight bits. `||` denotes octet concatenation; hexadecimal
values are in network byte order.

## Proquint word format

Interpret each pair of octets as an unsigned, big-endian 16-bit word `w`.
The five ASCII letters of its proquint **MUST** use these tables:

| Consonant index (4 bits) | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | A | B | C | D | E | F |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Letter | b | d | f | g | h | j | k | l | m | n | p | r | s | t | v | z |

| Vowel index (2 bits) | 0 | 1 | 2 | 3 |
| --- | --- | --- | --- | --- |
| Letter | a | i | o | u |

The bits of `w` map to the five letters in the following order:

| Letter | C | V | C | V | C |
| --- | --- | --- | --- | --- | --- |
| Bits | 15–12 | 11–10 | 9–6 | 5–4 | 3–0 |

That is:

```
quint(w) = C[(w >> 12) & 15] || V[(w >> 10) & 3]
        || C[(w >> 6) & 15]  || V[(w >> 4) & 3] || C[w & 15]
```

The encoding within a word is the original proquint high-bit-first
mapping; one word represents two octets.

## ID normalization and label

Let the four input octets be `a[0] || a[1] || b[0] || b[1]`,
where `a` and `b` are unsigned, big-endian 16-bit words. Define:

```
normalize(a || b) = min(a, b) || max(a, b)
label(a || b)     = quint(min(a, b)) || "-" || quint(max(a, b))
```

The hyphen is ASCII `0x2D`. The label **MUST** contain exactly eleven
lowercase ASCII octets. Sorting the *two words* is specific to this
proposal, not part of general proquint encoding: inputs `a || b` and
`b || a` refer to the same ID. Equal-word (“twin”) IDs have a single
input arrangement. The number of canonical IDs is
`2^16 × (2^16 + 1) / 2 = 2,147,516,416`.

## Decoding and comparison

A decoder **MUST** accept exactly `CVCVC-CVCVC`, using the tables above,
with the hyphen at octet offset 5. It **MUST** reject bytes outside the
required position-specific alphabets, including uppercase letters;
`aaaaa-aaaaa` is invalid, not another spelling of `babab-babab`.
Decoding each word reverses the bit mapping above, then sorts the two
words to return `normalize(a || b)`. Thus
`decode(label(x)) = normalize(x)`.

A syntactically valid label with the two words in the opposite order
decodes to the same ID, but its bytes are **not** the canonical label.
Applications **SHOULD** decode and re-encode such input before comparing
labels or deriving nodes. A hash of a noncanonical label is a different
hash even when decoding the label yields the same ID.

## Namehash-format node

An application **MAY** derive a 32-byte node from the canonical label
`L = label(id)` using the single-label ERC-137 namehash calculation:

```
labelhash = keccak256(ASCII(L))
node      = keccak256(bytes32(0) || labelhash)
```

Implementations of this node derivation **MUST** obtain `L` by encoding
the normalized ID or by re-encoding a decoded label. In particular,
hashing the bytes of a valid but reversed input label directly yields
a *different* node. The node is a `bytes32` lookup key (256 bits);
the normalized ID remains a `bytes4` value (32 bits).
Applications can extend a node with child labels under ERC-137's
recursive namehash algorithm; this proposal defines the root-label
mapping, not child-label syntax or ownership.

## Test vectors

| Input `bytes4` | Normalized `bytes4` | Canonical label |
| --- | --- | --- |
| `0x00000000` | `0x00000000` | `babab-babab` |
| `0xffffffff` | `0xffffffff` | `zuzuz-zuzuz` |
| `0x00010002` | `0x00010002` | `babad-babaf` |
| `0x00020001` | `0x00010002` | `babad-babaf` |
| `0x23456789` | `0x23456789` | `fataj-kivan` |

Reserving endpoints is application policy; the reference core tombstones
`0x00000000` and `0xffffffff`. The reference core also reserves the 65,536 equal-word
("twin") IDs as unregisterable application policy, leaving `2^31 − 2^15 = 2,147,450,880`
registerable canonical IDs (`MAX_SUPPLY`). A node→ID table that uses zero as its
unindexed sentinel cannot represent the canonical ID `0x00000000`;
such tables need an explicit presence marker.

For example, `babaf-babad` decodes to `0x00010002`; its canonical
label is `babad-babaf`. Its raw namehash differs from the node derived
from `babad-babaf`.

# Rationale

The original proquint mapping makes each 16-bit word independently
pronounceable. The additional word ordering collapses a pair and its
reversal into one ID; this reduces the number of IDs from `2^32`
ordered inputs to the count above. The hyphen makes the word boundary
explicit. Strict per-position decoding prevents malformed labels from
aliasing valid ones. ERC-137's node format permits node-indexed
applications to use the same canonical label without making a node
the underlying ID.

# Backwards Compatibility

The current `LibProquint` implementation in this repository selects
the *low* bit groups first within a word, unlike the original proquint
order specified here. For `0x00010002`, it produces `dabab-fabab`
instead of `babad-babaf`; consequently the nodes also differ.
Compatibility and adoption require an explicit encoding decision.
See [`format-compat.md`](format-compat.md).

# Security Considerations

IDs and their nodes are publicly enumerable. A pronounceable label
and its namehash do not attest to ownership or conceal an ID.
Applications should check the canonical label/ID before acting
on a spoken or typed value and establish authority using their
own rules. Sorting makes a reversed pair an alias by design;
hashing unnormalized text bypasses that alias rule.

# References

- Wilkerson, [*A Proposal for Proquints: Identifiers that are
  Readable, Spellable, and Pronounceable*](https://arxiv.org/html/0901.4016),
  2009.
- Rayner, [*Proquints: Readable, Spellable, and Pronounceable
  Identifiers*](https://www.ietf.org/archive/id/draft-rayner-proquint-11.txt),
  Internet-Draft revision 11 (expired; not an RFC).
- Wilcox-O'Hearn, [*Names: Decentralized, Secure, Human-Meaningful:
  Choose Two*](https://web.archive.org/web/20120204172516/http:/zooko.com/distnames.html).
- [ERC-137](https://eips.ethereum.org/EIPS/eip-137), namehash algorithm.
- [`privacy.md`](privacy.md) (local): external resolver/ZK privacy research;
  not part of this format.

This is a local ERC-style proposal, not an assigned ERC. Source-rights and
submission considerations remain in [`format-compat.md`](format-compat.md).
