// One transaction, from the button to the block. Every write outside the registration flow goes through these five states
// (hooks/useTx.ts); registering has its own, longer path in claim.ts.
//
//   idle ──send──▶ wallet ──confirmed in wallet──▶ confirming ──mined──▶ success
//                    │                                │
//                    └──rejected / could not send──┐  └──reverted / replaced / lost track──┐
//                                                  ▼                      ▼
//                                                failed ◀──────────────────────────────────┘   (send again, or reset, from failed or success)
//
// `busy` is wallet or confirming: a transaction is under way. A dialog refuses to close only during `wallet`.
// This file imports nothing, so it runs as it is under `npm test`.

/** rejected: refused in the wallet. error: never sent. reverted: mined and failed. replaced: cancelled or swapped
 *  for another transaction in the wallet. unconfirmed: sent, but its receipt could not be read, so its fate is unknown. */
export type TxFailure = 'rejected' | 'error' | 'reverted' | 'replaced' | 'unconfirmed'

export type TxState =
  | { kind: 'idle' }
  | { kind: 'wallet' }                                   // waiting for a yes or no in the wallet
  | { kind: 'confirming'; hash: string }                 // sent; waiting for a block
  | { kind: 'success'; hash: string }
  | { kind: 'failed'; reason: TxFailure; message: string; hash?: string }

type Err = { message?: string; shortMessage?: string; name?: string } | null | undefined

const said = (e: Err) => `${e?.shortMessage ?? ''} ${e?.message ?? ''} ${e?.name ?? ''}`
const wasRejected = (e: Err) => /user rejected|user denied|rejected the request|UserRejected/i.test(said(e))
const wrongChain = (e: Err) => /chain/i.test(said(e)) && /does not match|mismatch/i.test(said(e))
// the receipt could not be fetched (network, RPC, timeout): that says nothing about the transaction itself
const lostTrack = (e: Err) => !/revert/i.test(said(e)) && /http|fetch|network|timeout|timed out|rpc|not found|rate limit|socket|offline/i.test(said(e))

/** A failure in words a person can act on. */
export function txFailText(reason: TxFailure, e: Err): string {
  if (reason === 'rejected') return 'Cancelled in your wallet. Nothing was sent.'
  if (reason === 'replaced') return 'That transaction was cancelled or replaced in your wallet, so this did not happen.'
  if (reason === 'unconfirmed') return 'Could not confirm it: the network did not answer. It may still go through, so check your wallet before sending again.'
  if (reason === 'error' && wrongChain(e)) return 'Your wallet is on another network. Switch it to this app’s network and try again.'
  const detail = (e?.shortMessage ?? e?.message ?? '').trim().split('\n')[0].slice(0, 160)
  if (reason === 'reverted') return detail ? `The transaction failed on-chain: ${detail}` : 'The transaction failed on-chain. Nothing changed.'
  return detail ? `Could not send it: ${detail}` : 'Could not send it. Try again.'
}

/** The state, from what the wallet library reports. Total: every combination lands on exactly one state. */
export function txState(s: {
  isPending: boolean          // the wallet has the request and has not answered
  hash?: string | null        // set once the wallet has sent it
  isSuccess: boolean          // a receipt says it succeeded
  writeError?: Err            // the wallet refused, or sending failed
  receiptError?: Err          // it was mined and reverted, or the receipt could not be had
  replaced?: boolean          // the wallet cancelled it or put another transaction in its place
}): TxState {
  if (s.isPending) return { kind: 'wallet' }
  if (s.hash) {
    if (s.replaced) return { kind: 'failed', reason: 'replaced', message: txFailText('replaced', null), hash: s.hash }
    if (s.receiptError) {
      const reason: TxFailure = lostTrack(s.receiptError) ? 'unconfirmed' : 'reverted'
      return { kind: 'failed', reason, message: txFailText(reason, s.receiptError), hash: s.hash }
    }
    return s.isSuccess ? { kind: 'success', hash: s.hash } : { kind: 'confirming', hash: s.hash }
  }
  if (s.writeError) {
    const reason: TxFailure = wasRejected(s.writeError) ? 'rejected' : 'error'
    return { kind: 'failed', reason, message: txFailText(reason, s.writeError) }
  }
  return { kind: 'idle' }
}

export const txBusy = (t: TxState): boolean => t.kind === 'wallet' || t.kind === 'confirming'
