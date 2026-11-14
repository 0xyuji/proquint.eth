# Privacy research for proquint IDs (not part of the ERC draft)

**No implementation or privacy claim yet.** The identifier standard in [`ERC.md`](ERC.md)
defines a public, reversible 4-byte label. Its node hash is enumerable; on-chain ERC-721
ownership, payment history and public resolver records reveal links. An 11-byte label is a
neutral/pseudonymous handle, not a secret or a shielded identity.

## Layers that might add limited privacy

| Approach | Layer | What it can hide | What it cannot hide / new trust |
| --- | --- | --- | --- |
| Do not publish an `addr` or identifying text record | External resolver/client policy | Unnecessary public profile data | Public NFT owner, transfers, sender of transactions, queried name |
| ERC-5564 one-time stealth addresses, with an ERC-6538-style meta-address lookup | External resolver + wallet | Link between *individual incoming payments* and a recipient spending key, if client-side derivation/scanning works | Public ID owner; persistent resolver meta-address can link names; announcements and network metadata; recovery/key management |
| ERC-3668 CCIP-Read / ENSIP-10 external resolution | Resolver + gateway | Keep large records off-chain, support access-controlled responses | Gateway learns queries/IP and can censor/track; client must authenticate replies and handle reverts; not ENS registry integration |
| ZK proof of an off-chain credential/secret | External verifier or resolver | Selective disclosure of *the credential*, not necessarily the ID owner | On-chain owner and ID are public; circuit/trusted setup or proof system, revocation, replay and nullifier rules |
| ZK proof of ownership of a public NFT | New authority scheme (core change if used for writes/transfers) | At most avoids exposing an off-chain witness; the public `ownerOf` still reveals the wallet | Cannot make the present ownership mapping private. Avoid adding verifier/proof storage to this immutable core without a separately reviewed threat model. |

## Minimal experiment (external, no core changes)

1. Choose **one** goal: private payment destinations, selective credential disclosure, or
   private resolution queries. These are distinct properties. Do not call the whole ID private.
2. For private payments, test an external resolver that returns or references a stealth
   meta-address; a wallet derives fresh one-time addresses following ERC-5564. Test whether
   listing the same meta-address for multiple IDs defeats unlinkability and whether off-chain
   scanning, announcement delivery and recoverability work. Do not change `Registry`.
3. For a ZK credential, bind a proof to chain ID, core address, canonical ID/node, action,
   expiration and a unique nonce/nullifier. Define how to check **current** ownership (reclaims
   and transfers invalidate old authority), revocation and who can publish records. If the
   verifier consults `ownerOfId`, it does not conceal the owner. Keep prover/verifier costs and
   keys outside the core until there is an actual privacy benefit to measure.
4. Test adversarial cases: public enumeration of all canonical IDs, reuse of a proof after
   transfer/reclaim, different-chain replay, stale cache, gateway tracking/censorship, wallet
   sending to a stale/zero record, and permanent linkage from a reused payment key.

**Gate:** demonstrate an end-to-end privacy improvement against a stated observer (on-chain,
gateway, wallet provider, or counterparty), without obscuring that the public ID and token owner
remain visible. If that cannot be done, retain the simpler external resolver and make no core
privacy changes.

## Primary references

- [ERC-137](https://eips.ethereum.org/EIPS/eip-137): namehash is a lookup algorithm, not
  anonymity.
- [ERC-5564](https://eips.ethereum.org/EIPS/eip-5564): stealth addresses for individual
  payments.
- [ERC-6538](https://eips.ethereum.org/EIPS/eip-6538): stealth meta-address registry.
- [ERC-3668](https://eips.ethereum.org/EIPS/eip-3668), especially Security Considerations:
  offchain gateways can fingerprint resolver queries.
- [ENSIP-10](https://docs.ens.domains/ensip/10) and
  [ENSIP-23](https://docs.ens.domains/ensip/23): resolver entrypoints and ENS-specific
  traversal; neither confers privacy or makes this ID system an ENS deployment.
