import { useState } from 'react'
import { useChainId, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { txState, txBusy, type TxState } from '../libs/state/tx'

/**
 * One contract write and its receipt, as a single named state (libs/state/tx.ts):
 * idle, wallet, confirming, success or failed.
 *
 * `writeContract` is wagmi's with one thing added: the app's chain. With it the wallet library refuses to send
 * while the wallet is on another network, instead of sending the same call (and its ETH) there.
 * A transaction the wallet cancelled or swapped for another one is a failure, not a success: its receipt is
 * for a different transaction.
 */
export function useTx() {
  const chainId = useChainId()
  const { writeContract: write, data: hash, isPending, error: writeError, reset } = useWriteContract()
  const [swapped, setSwapped] = useState<string | null>(null) // the hash that was cancelled or replaced
  const { isSuccess, error: receiptError } = useWaitForTransactionReceipt({
    hash,
    chainId,
    onReplaced: (r) => { if (r.reason !== 'repriced') setSwapped(r.replacedTransaction.hash) }, // repriced: the same call, sped up
  })
  const writeContract: typeof write = (variables, options) => write({ ...variables, chainId } as typeof variables, options)
  const state: TxState = txState({ isPending, hash, isSuccess, writeError, receiptError, replaced: !!hash && swapped === hash })
  return { writeContract, reset, hash, state, busy: txBusy(state) }
}
