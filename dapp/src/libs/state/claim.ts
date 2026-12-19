// Claiming a name, as one named stage at a time. The steps and effects that move it along live in
// components/name/ClaimFlow.tsx; this names where they are, so the screen, a test and an
// agent all read the same word (it is on the card as data-state).
//
//   connect ─▶ checking ─▶ choose ─▶ mining ─▶ reserve-wallet ─▶ reserve-sending ─▶ reserve-confirming
//                 ▲                                │ rejected                              │
//                 └────────────────────────────────┘                                       ▼
//   done ◀─ claim-confirming ◀─ claim-wallet ◀─ ready ◀──── 25 seconds ──── waiting ◀──────┘
//                    │ failed          │ rejected  ▲
//                    └─────────────────┴───────────┘                 (start over: back to choose, from waiting or ready)
//
//   elsewhere: a reservation for a different name is waiting; this page points at it instead.
//
// This file imports nothing, so it runs as it is under `npm test`.

export type ClaimStep = 'setup' | 'commit' | 'wait' | 'register'

export type ClaimStage =
  | 'elsewhere'
  | 'connect'             // no wallet yet
  | 'checking'            // is it free? still reading
  | 'choose'              // years and receiver chosen here; ready to reserve
  | 'mining'              // the browser is doing the proof of work
  | 'reserve-wallet'      // the reservation is waiting in the wallet
  | 'reserve-sending'     // handed over; not yet seen on the network
  | 'reserve-confirming'  // waiting for its block
  | 'waiting'             // the reveal delay is counting down
  | 'ready'               // the delay is over: it can be claimed
  | 'claim-wallet'        // the claim is waiting in the wallet
  | 'claim-confirming'    // waiting for its block
  | 'done'

export function claimStage(s: {
  step: ClaimStep
  pendingElsewhere: boolean
  hasWallet: boolean
  availabilityLoading: boolean
  isMining: boolean
  isPending: boolean      // a request is waiting in the wallet
  isConfirming: boolean   // a sent transaction is waiting for its block
  isSuccess: boolean      // the latest transaction succeeded
  timeLeft: number        // seconds of reveal delay left
}): ClaimStage {
  switch (s.step) {
    case 'setup':
      if (s.pendingElsewhere) return 'elsewhere'
      if (!s.hasWallet) return 'connect'
      if (s.availabilityLoading) return 'checking'
      if (s.isMining) return 'mining'
      if (s.isPending) return 'reserve-wallet'
      return 'choose'
    case 'commit':
      if (s.isPending) return 'reserve-wallet'
      return s.isConfirming ? 'reserve-confirming' : 'reserve-sending'
    case 'wait':
      if (s.isPending) return 'claim-wallet'
      return s.timeLeft > 0 ? 'waiting' : 'ready'
    case 'register':
      if (s.isSuccess) return 'done'
      return s.isPending ? 'claim-wallet' : 'claim-confirming'
  }
}
