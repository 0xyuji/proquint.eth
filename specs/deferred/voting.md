# Deferred research — off-chain snapshot voting

**Not active scope; no governance design or contract change.** A future
Snapshot-style strategy may count names held at a selected block, then apply
`weight = sqrt(eligible balance)` off chain. This is a research seam, not a
promise of one-person-one-vote or Sybil resistance: splitting names across
addresses can increase the sum of square-root weights.

`ERC721.balanceOf` counts owned records, including expired ones until burn
or same-ID re-registration. `ownerOf(uint256)` likewise reports the stored
holder after expiry, whereas `Registry.ownerOfId(bytes4)` returns zero once
the name is not live. A voting strategy must **choose** whether to count
stored tokens or only live names, and how to enumerate eligible IDs at the
snapshot block. Ownership/expiry at a snapshot block needs an archive-state read or
an external event indexer; the core stores no vote checkpoints and
`NodeIndex` is not needed for ID-keyed voting.

No proposal for a governor, on-chain voting, quorum, delegation, custody,
signature authentication, or snapshot execution belongs in the core.
Economics and lifecycle remain immutable within this deployment.
