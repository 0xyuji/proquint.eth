# Format compatibility note

`docs/ERC.md` describes the original proquint bit order; `LibProquint` currently uses low-bit
groups first. For `0x00010002` the draft gives `babad-babaf`, while `LibProquint` encodes
`dabab-fabab`; corresponding namehash nodes differ.

Until the encoding/versioning decision is made, do not claim conformance to the original format
or change `LibProquint`/namehash/artwork silently. Shared vectors and a format decision should land
together.
