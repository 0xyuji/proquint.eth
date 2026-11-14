# Yearly attendance vs stake-backed permanence — research note

**Status: R&D, not a deployment plan.** The core question is whether an ID-as-NFT should require
repeated participation to remain useful, or whether paid-up ownership can be effectively permanent.
Do not infer a stake protocol or bridge integration from this note.

## What the current core actually does

- `Registrar.renew(bytes5)` is payable and permissionless: **any address** can renew any minted
  name through grace, without the owner's signature, a stake module, or a bridge role. The deadline
  extends from the *old expiry*, not from the current time. Past grace, renew reverts.
- `renew` has **no `noBatching` guard**; `commit` and every `register*` entry point do. A generic
  external caller could loop over `renew` with independently quoted payments. Such a loop would
  be all-or-nothing unless it explicitly catches failed calls. No privileged batch-renew function
  is required in the core. `test_renew_externalBatchNeedsNoSpecialAccess` demonstrates a
  **test-only** unprivileged two-name caller; this is not a proposed deployment or evidence that
  anyone will operate a keeper.
- `MAX_YEARS = 12`, and a third party can renew annually. The pricing curve discounts repeated
  one-year extensions relative to buying many years up front, but neither the original owner nor
  any other *human* must return yearly. **Strict owner attendance is not enforced by this code.**

## The actual design tension

The original stake idea was a *permanent-ish buy backed by a deposit*: prefund a name and let that
capital maintain it. This works against yearly attendance if an unattended agent can keep renewing
indefinitely. The existing `ReputationStake` sidecar does exactly that for as long as its credit
lasts and a keeper calls it; it neither makes the name permanent nor requires its owner to return.
Because the core has no stake hooks or special access, removing or not deploying the sidecar does
not change core behavior. A generic sponsor could still pay `renew` directly.

Research decision to make **before** calling this an attendance system:

1. Does "attendance" mean **a payment/renewal happened** (sponsors and bots count), or **the
   owner's current intent** (sponsors and bots must not count)?
2. If owner intent is essential, can an owner authorize a keeper for a limited period without
   defeating the goal? A permissionless `renew` cannot establish owner presence; adding an owner
   signature/authorization is a core rule change, not a sidecar feature.
3. Is the 12-year up-front term compatible with "yearly" attendance? If not, changing that cap
   needs explicit review of pricing, grace, premium and existing tests.

Until those questions are answered, describe the current design as **time-limited paid registration
with cheap repeated renewal**, not proof of yearly owner attendance. Keep stake-backed permanence,
external keeper/batch utilities, and bridges outside the core research scope. No assertion about
Sybil resistance follows from one transaction per `register*`: distinct transactions can still
come from the same person or automated accounts.
