import { useState, useEffect, useRef } from 'react'
import { useAccount, useReadContract } from 'wagmi'
import { useConnectModal } from '@rainbow-me/rainbowkit'
import { useTx } from '../../hooks/useTx'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { Sheet } from './Sheet'
import { NameMark } from '../name/parts'
import { PROQUINT_ABI, REGISTRAR_ABI } from '../../libs/abi/ERC721ABI'
import { bytes4ToProquint, calculateRenewPrice, formatPrice } from '../../libs/proquint'

interface ExtendModalProps {
  open: boolean
  onClose: () => void
  nameId: `0x${string}`
  currentExpiry?: bigint
}

export function ExtendModal({ open, onClose, nameId, currentExpiry }: ExtendModalProps) {
  const { address } = useAccount()
  const { openConnectModal } = useConnectModal()
  const [years, setYears] = useState(1)
  // the expiry the extension was sent from: what the dates are counted from once it is on its way,
  // so the fresh expiry read after success does not add the years a second time
  const [sentFrom, setSentFrom] = useState<bigint | null>(null)

  const { writeContract, reset, state: tx, busy } = useTx() // idle, wallet, confirming, success or failed
  const isPending = tx.kind === 'wallet'
  const isConfirming = tx.kind === 'confirming'
  const isSuccess = tx.kind === 'success'

  const { data: expiryTs, refetch: refetchExpiry } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: [nameId],
    query: { enabled: !!nameId },
  })

  // the chain's own answer first: the caller's copy may be from before an earlier extension
  const live = expiryTs ?? currentExpiry ?? 0n
  // read it afresh each time the dialog opens: the page's copy can be from before an extension
  // that was still confirming when the dialog was last closed
  // (only that first read is waited for: the page behind reads the same value every few seconds, and the
  // button must not go grey each time it does)
  const [checked, setChecked] = useState(false)
  useEffect(() => {
    if (!open) return
    let off = false
    setChecked(false)
    void refetchExpiry().finally(() => { if (!off) setChecked(true) })
    return () => { off = true }
  }, [open, refetchExpiry])
  // once sent, everything shown is counted from the expiry it was sent from, so the fresh read that
  // follows success does not add the years, or price the next extension, on screen
  const expiry = tx.kind === 'idle' || tx.kind === 'failed' ? live : sentFrom ?? live
  const remaining = expiry ? Math.max(0, Number(expiry) - Math.floor(Date.now() / 1000)) : 0
  const price = calculateRenewPrice(years, remaining)

  // `renew` is only valid while the name is active or inside its grace window
  // (Registrar: `block.timestamp <= expiry + GRACE_PERIOD`). The `expiry(bytes4)` view
  // returns 0 for free names, which is also correctly blocked here.
  const expiryNum = expiry ? Number(expiry) : 0
  const renewable = expiryNum > 0 && Math.floor(Date.now() / 1000) <= expiryNum + CONSTANTS.GRACE_PERIOD
  const canExtend = renewable && years >= 1 && years <= CONSTANTS.MAX_YEARS && price > 0n && checked

  const handleExtend = () => {
    if (!address || !nameId) return
    setSentFrom(expiry)
    // renew(input: bytes5) — bytes1(yrs) ++ bytes4(id)
    const input = `0x${years.toString(16).padStart(2, '0')}${nameId.slice(2)}` as `0x${string}`
    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: REGISTRAR_ABI,
      functionName: 'renew',
      args: [input],
      value: price,
    })
  }

  // Reset state when modal closes
  useEffect(() => {
    if (!open) {
      setYears(1)
      setSentFrom(null)
      reset()
    }
  }, [open, reset])

  // Close by itself two seconds after success. The page behind re-renders every second and hands over a new
  // onClose each time, so the timer keeps the latest one in a ref and is not restarted by it.
  const close = useRef(onClose)
  useEffect(() => { close.current = onClose })
  useEffect(() => {
    if (!isSuccess) return
    void refetchExpiry()
    const timer = setTimeout(() => close.current(), 2000)
    return () => clearTimeout(timer)
  }, [isSuccess, refetchExpiry])

  if (!open) return null

  const expiryDate = expiry ? new Date(Number(expiry) * 1000) : null
  // Registrar extends from the existing expiry, including during grace.
  const newExpiryDate = expiry ? new Date((Number(expiry) + years * 365 * 24 * 60 * 60) * 1000) : null
  // a name holds 12 years at most: how many whole years can still be added
  const room = Math.floor((CONSTANTS.MAX_YEARS * 365 * 24 * 60 * 60 - remaining) / (365 * 24 * 60 * 60))

  const day = (d: Date) => d.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' })
  const yearsHeld = Math.floor(remaining / (365 * 24 * 60 * 60))
  const name = bytes4ToProquint(nameId)

  return (
    <Sheet kicker="Extend" label={`Extend ${name}`} title={<NameMark name={name} size="md" />} onClose={onClose} locked={tx.kind === 'wallet'} state={tx.kind}>
      <p className="sheet-lead">Add years to it. Anyone can extend any name, for whoever holds it.</p>

      {!renewable && expiryNum > 0 && <div className="sheet-msg warn">Its grace has ended: it is at a premium now and can be claimed again, not extended.</div>}
      {!renewable && expiryNum === 0 && (expiryTs !== undefined || currentExpiry !== undefined) && <div className="sheet-msg warn">It is not registered, so it can be claimed rather than extended.</div>}

      {renewable && room < 1 && !isSuccess && <div className="sheet-msg warn">A name holds {CONSTANTS.MAX_YEARS} years at most, and this one has more than {CONSTANTS.MAX_YEARS - 1} left. A year can be added once it is down to {CONSTANTS.MAX_YEARS - 1}.</div>}

      {renewable && (room >= 1 || isSuccess) && (
        <>
          <div className="stepper" role="group" aria-label="Years to add">
            <button type="button" className="stepper-b" onClick={() => setYears(Math.max(1, years - 1))} disabled={years <= 1 || busy || isSuccess} aria-label="One year less">−</button>
            <div className="stepper-v"><b>{years}</b> year{years > 1 ? 's' : ''}</div>
            <button type="button" className="stepper-b" onClick={() => setYears(Math.min(CONSTANTS.MAX_YEARS, years + 1))} disabled={years >= Math.min(CONSTANTS.MAX_YEARS, room) || busy || isSuccess} aria-label="One year more">+</button>
          </div>

          <dl className="bill">
            {expiryDate && <div><dt>Expires now</dt><dd>{day(expiryDate)}</dd></div>}
            {newExpiryDate && <div><dt>After extending</dt><dd>{day(newExpiryDate)}</dd></div>}
            <div className="bill-total"><dt>Cost</dt><dd>{formatPrice(price)} ETH <span>+ gas</span></dd></div>
          </dl>
          <p className="claim-hint">{yearsHeld >= 1
            ? `It already has ${yearsHeld} year${yearsHeld > 1 ? 's' : ''} on it, so each year added costs more: the price doubles with every year a name holds. Extending once a year costs the least.`
            : 'The first year costs the base price; each year after that costs twice the one before. Extending once a year costs the least.'}</p>
        </>
      )}

      {tx.kind === 'failed' && <div className="sheet-msg bad" role="alert">{tx.message}</div>}
      {isConfirming && <div className="sheet-msg"><span className="spinner" aria-hidden="true" />Extending…</div>}
      {isSuccess && <div className="sheet-msg ok">Extended to {newExpiryDate ? day(newExpiryDate) : 'its new date'}.</div>}

      {isSuccess
        ? <button type="button" className="sheet-go" onClick={onClose}>Done</button>
        : !address
          ? <button type="button" className="sheet-go" onClick={() => openConnectModal?.()} disabled={!canExtend}>Connect wallet to extend</button>
          : <button type="button" className="sheet-go" onClick={handleExtend} disabled={!canExtend || busy}>{isPending ? 'Confirm in your wallet' : isConfirming ? 'Extending…' : `Extend for ${formatPrice(price)} ETH`}</button>}
    </Sheet>
  )
}
