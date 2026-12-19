// The life of a name, as the contract defines it. One vocabulary for every screen.
//
//   free ──register──▶ active ──expiry passes──▶ grace ──300 days──▶ premium ──65 days──▶ free
//                        │ ▲                       │                    │
//                        │ └───────extend──────────┘                    └──claim at a premium──▶ active
//                        └──burn──▶ burned ──15 days──▶ premium
//
//   reserved: both halves are the same ("twins"). Never registerable.
//
// The contract's `phase(bytes4)` view returns a number; PHASES is that number's meaning, in its order.
// This file imports nothing, so it runs as it is under `npm test`.

export const PHASES = ['free', 'active', 'grace', 'premium', 'reserved', 'burned'] as const
export type Phase = typeof PHASES[number]

/** What `phase()` returned, as a name. `undefined` while the read is still out: never guess a phase. */
export function phaseOf(raw: unknown): Phase | undefined {
  if (raw === undefined || raw === null) return undefined
  return PHASES[Number(raw)]
}

/** Someone holds it: it has an owner, an expiry, and can be extended. */
export const isLive = (p: Phase | undefined): p is 'active' | 'grace' => p === 'active' || p === 'grace'

/** Anyone can register it now (at the base price when free, with a surcharge when at premium). */
export const isClaimable = (p: Phase | undefined): p is 'free' | 'premium' => p === 'free' || p === 'premium'

/** What a name's page shows. Exactly one of these at any time. */
export type NameView =
  | 'invalid'       // the address bar does not hold a name
  | 'unconfigured'  // no contract chosen in Settings
  | 'checking'      // reads still out
  | 'reserved'      // a twin: shown, never claimable
  | 'burned'        // waiting out the 15 days before its premium
  | 'claim'         // free or at premium, or a claim is under way: the claim card
  | 'registered'    // held: holder, life, ownership, records
  | 'unknown'       // it cannot be read: its phase, or the holder of a name that is held

export function nameView(s: {
  valid: boolean
  contractSet: boolean
  phase: Phase | undefined
  hasHolder: boolean
  holderLoading: boolean
  claiming: boolean
  phaseFailed?: boolean // the read of its phase came back with an error: waiting will not help
}): NameView {
  if (!s.valid) return 'invalid'
  if (!s.contractSet) return 'unconfigured'
  if (s.claiming) return 'claim' // a claim keeps its card until it is done with, even once the name reads as held
  switch (s.phase) {
    case undefined: return s.phaseFailed ? 'unknown' : 'checking'
    case 'free':
    case 'premium': return 'claim'
    case 'reserved': return 'reserved'
    case 'burned': return 'burned'
    case 'active':
    case 'grace': return s.hasHolder ? 'registered' : s.holderLoading ? 'checking' : 'unknown'
  }
}
