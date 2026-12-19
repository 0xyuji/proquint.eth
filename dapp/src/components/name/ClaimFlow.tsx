import { useState, useEffect, useMemo, useRef } from 'react'
import { useNavigate } from 'react-router-dom'
import { useAccount, useChainId, usePublicClient, useReadContract, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { useConnectModal } from '@rainbow-me/rainbowkit'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI, REGISTRAR_ABI } from '../../libs/abi/ERC721ABI'
import { validateProquint, proquintToBytes4, calculatePrice, bytes4ToProquint, formatPrice } from '../../libs/proquint'
import { mineCommitment, checkCommitmentAge, savePendingReveal, loadPendingReveal, clearPendingReveal, type CommitmentData } from '../../libs/commitment'
import { useAvailability } from '../../hooks/useAvailability'
import { useTx } from '../../hooks/useTx'
import { AddressInput } from '../utils/AddressInput'
import { TxRef } from '../utils/TxRef'
import { CheckIcon } from './parts'
import { Knot } from '../shell/Knot'
import { claimStage, type ClaimStep as Step } from '../../libs/state/claim'
import { txState } from '../../libs/state/tx'

/** The four steps of a registration, each in a line. */
const STEPS: [string, string][] = [
  ['Choose', 'Select a registration period and a recipient.'],
  ['Reserve', 'Submit a commitment that keeps the name private. No fee beyond gas; your browser completes a short proof of work first.'],
  ['Wait', 'A 25-second delay prevents anyone from front-running your registration.'],
  ['Claim', 'Pay to complete the registration, within 25 minutes of reserving.'],
]

/**
 * Claiming a name, on the name's own page: choose the years and who gets it, reserve it (a free commit
 * with proof of work), wait out the reveal delay, then claim it by paying. The registration logic is the
 * former RegisterForm's: the same commitment, the same calls with the same arguments and value, the same gates.
 * What differs is around them:
 *   - the recipient counts only while "Another address" is the choice on screen;
 *   - a reservation waiting for another name is pointed at (or dropped once it can no longer be claimed)
 *     instead of taking the page over;
 *   - every send names the app's chain, so a wallet on another network refuses instead of sending there;
 *   - a transaction the wallet cancelled or replaced is a failure, not a success;
 *   - years and recipient are frozen while the proof of work runs, and the countdown allows for the gap
 *     between the browser's clock and the chain's.
 * Where it stands is one named stage (libs/state/claim.ts), shown on the card as data-state.
 */
export function ClaimFlow({ name, onEngaged }: { name: string; onEngaged?: (engaged: boolean) => void }) {
  const navigate = useNavigate()
  const { openConnectModal } = useConnectModal()
  const { address } = useAccount()
  const chainId = useChainId()
  const publicClient = usePublicClient()
  const [proquint, setProquint] = useState(name)
  const [years, setYears] = useState(1)
  const [receiver, setReceiver] = useState('')
  const [resolvedReceiver, setResolvedReceiver] = useState<string | null>(null)
  const [step, setStep] = useState<Step>('setup')
  // tell the page while a claim is under way, so it keeps this card up when the name turns registered
  useEffect(() => { onEngaged?.(step !== 'setup') }, [step, onEngaged])
  // the page owns the name: follow it if the page moves to another one
  useEffect(() => { if (step === 'setup') setProquint(name) }, [name]) // eslint-disable-line react-hooks/exhaustive-deps
  // a reservation waiting for a different name: point at it rather than take over this page
  // kept with the wallet and chain it was found for, so switching either never shows another wallet's
  const [pendingFound, setPendingFound] = useState<{ name: string; holder: string } | null>(null)
  const holderKey = address ? `${chainId}:${address.toLowerCase()}` : ''
  const pendingElsewhere = pendingFound && pendingFound.holder === holderKey ? pendingFound.name : null
  const [forOther, setForOther] = useState(false)
  const [commitmentData, setCommitmentData] = useState<CommitmentData | null>(null)
  const [timeLeft, setTimeLeft] = useState(0)
  const [commitTxConfirmed, setCommitTxConfirmed] = useState(false)
  const [commitTxHash, setCommitTxHash] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [isMining, setIsMining] = useState(false)

  const normalizedId: `0x${string}` | null = (() => {
    try {
      return validateProquint(proquint) ? proquintToBytes4(proquint) : null
    } catch {
      return null
    }
  })()
  const normalizedProquint = normalizedId ? bytes4ToProquint(normalizedId).toLowerCase() : null

  const { availability } = useAvailability(proquint)
  const { writeContract, data: hash, isPending, error: writeError, reset } = useWriteContract()
  // a transaction cancelled in the wallet, or swapped for another, still comes back with a receipt: the other one's
  const [swapped, setSwapped] = useState<string | null>(null)
  const { data: receipt, isLoading: isConfirming, isSuccess: mined, error: txError } = useWaitForTransactionReceipt({
    hash,
    chainId,
    onReplaced: (r) => { if (r.reason !== 'repriced') setSwapped(r.replacedTransaction.hash) }, // repriced: the same call, sped up
  })
  const replaced = !!hash && swapped === hash
  const isSuccess = mined && !replaced
  // still here, and still the wallet that began: checked after the proof of work, which takes a while
  const alive = useRef(true)
  useEffect(() => { alive.current = true; return () => { alive.current = false } }, [])
  const walletNow = useRef(address)
  useEffect(() => { walletNow.current = address }, [address])
  const restoring = useRef(false)   // the saved reservation is being looked up: do not start a second one over it
  const registering = useRef(false) // a claim is being sent: a second click must not send another

  // Persist the hash as soon as the wallet submits; a reload during confirmation must not
  // lose the secret. Restoration only offers reveal after the commitment exists on-chain.
  useEffect(() => {
    const committer = commitmentData?.wallet ?? address // the wallet that reserved, even if another is selected by now
    if (step === 'commit' && hash && commitmentData && committer) {
      savePendingReveal(chainId, CONTRACTS.ProquintNFT, committer, {
        data: commitmentData, transactionHash: hash,
      })
    }
  }, [step, hash, commitmentData, chainId, address])

  // Price in wei based on years (twin IDs are unregisterable)
  const price = useMemo(() => {
    if (!proquint || !validateProquint(proquint)) return 0n
    return calculatePrice(years)
  }, [proquint, years])

  // Premium surcharge — matches Registrar.registerPremium:
  //   premium = PREMIUM_START * (PREMIUM_PERIOD - (now - (expiry + GRACE))) / PREMIUM_PERIOD
  const premium = useMemo(() => {
    if (availability.status !== 'premium' || !availability.expiry) return 0n
    const now = Math.floor(Date.now() / 1000)
    const premiumStart = availability.expiry + CONSTANTS.GRACE_PERIOD
    const elapsed = now - premiumStart
    if (elapsed < 0 || elapsed >= CONSTANTS.PREMIUM_PERIOD) return 0n
    return (CONSTANTS.PREMIUM_START * BigInt(CONSTANTS.PREMIUM_PERIOD - elapsed)) / BigInt(CONSTANTS.PREMIUM_PERIOD)
  }, [availability])

  const totalPrice = price + premium

  // Caller primary (register() requires none; registerTo() is used otherwise).
  // A pointer to a fully-dead name doesn't count — `_registerAsPrimary` auto-clears it.
  const { data: primaryTokenId, refetch: refetchPrimary } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: address ? [address] : undefined,
    query: { enabled: !!address },
  })

  const primaryId = primaryTokenId && primaryTokenId !== '0x00000000'
    ? (primaryTokenId as `0x${string}`)
    : undefined
  // expiry(bytes4) returns 0 once the pointed-at name is fully free
  const { data: primaryExpiry } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: primaryId ? [primaryId] : undefined,
    query: { enabled: !!primaryId },
  })

  const hasPrimary = !!primaryId && (primaryExpiry === undefined || primaryExpiry > 0n)

  // Premium registration mints as the caller's primary; gifts are blocked in this phase.
  // Two pointers don't count:
  // a pointer to this same id (self re-registration auto-clears it, `p == tokenId`) and a
  // pointer to a fully-dead name (auto-cleared by the expiry gate).
  const isPremiumEarly = availability.status === 'premium'
  const finalReceiver = address
  const { data: receiverPrimaryTokenId, refetch: refetchReceiverPrimary } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: finalReceiver ? [finalReceiver] : undefined,
    query: { enabled: isPremiumEarly && !!finalReceiver },
  })
  const receiverPrimaryId = receiverPrimaryTokenId !== undefined && receiverPrimaryTokenId !== '0x00000000'
    ? (receiverPrimaryTokenId as `0x${string}`)
    : undefined
  // expiry(bytes4) returns 0 once the pointed-at name is fully free (auto-cleared on register)
  const { data: receiverPrimaryExpiry } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'expiry',
    args: receiverPrimaryId ? [receiverPrimaryId] : undefined,
    query: { enabled: isPremiumEarly && !!receiverPrimaryId },
  })
  const recipientHasPrimary = !!receiverPrimaryId
    && receiverPrimaryId.toLowerCase() !== normalizedId?.toLowerCase()
    && (receiverPrimaryExpiry === undefined || receiverPrimaryExpiry > 0n)
  const premiumBlocked = isPremiumEarly && !!finalReceiver && recipientHasPrimary
  // clearing that primary from here: the contract allows it in any phase, and a lapsed primary has no page to do it on
  const clearTx = useTx()
  const cleared = clearTx.state.kind === 'success'
  useEffect(() => { if (cleared) { void refetchReceiverPrimary(); void refetchPrimary(); clearTx.reset() } }, [cleared]) // eslint-disable-line react-hooks/exhaustive-deps

  // A premium registration assigns the caller's primary; gifts are reserves only once free.
  // The recipient counts only while "Another address" is the choice on screen: a receiver left over from a
  // restored or abandoned reservation must never ride along unseen.
  const mintingToOther = forOther && !!address && !!resolvedReceiver && resolvedReceiver.toLowerCase() !== address.toLowerCase()
  const consentBlocked = isPremiumEarly && mintingToOther

  // The reveal opens on the chain's clock, not the browser's: how far the browser runs ahead of the latest
  // block (a lagging chain, an old latest block, a wrong system clock), so the countdown ends when the chain allows it.
  const [skewMs, setSkewMs] = useState(0)
  useEffect(() => {
    if (step !== 'wait' || !publicClient) return
    let cancelled = false
    publicClient.getBlock().then((b) => { if (!cancelled) setSkewMs(Date.now() - Number(b.timestamp) * 1000) }).catch(() => {})
    return () => { cancelled = true }
  }, [step, publicClient])

  // Start timer only after commit tx is confirmed
  useEffect(() => {
    if (step === 'wait' && commitTxConfirmed && commitmentData) {
      const committedAt = commitmentData.timestamp + skewMs
      const { waitTime } = checkCommitmentAge(committedAt)
      const initialTime = waitTime ? Math.ceil(waitTime / 1000) : 0
      setTimeLeft(initialTime)

      const interval = setInterval(() => {
        const { ready, waitTime } = checkCommitmentAge(committedAt)
        setTimeLeft(ready ? 0 : Math.ceil((waitTime || 0) / 1000))
      }, 100)

      return () => clearInterval(interval)
    }
  }, [step, commitTxConfirmed, commitmentData, skewMs])

  // Restore only a confirmed, still-unconsumed commitment for this chain/deployment/wallet.
  useEffect(() => {
    if (!address || !publicClient || step !== 'setup') return
    const pending = loadPendingReveal(chainId, CONTRACTS.ProquintNFT, address)
    if (!pending) return
    let cancelled = false
    let again: ReturnType<typeof setTimeout> | undefined
    let tries = 0
    restoring.current = true
    const restore = async () => {
      try {
        const committedAt = await publicClient.readContract({
          address: CONTRACTS.ProquintNFT, abi: REGISTRAR_ABI,
          functionName: 'commitments', args: [pending.data.commitment],
        }) as bigint
        if (cancelled) return
        if (committedAt === 0n) {
          // not on chain: used already, never sent, or still on its way. Look again for a while in case it lands.
          if (tries++ < 30) again = setTimeout(() => void restore(), 4000)
          return
        }
        const id = `0x${pending.data.data.slice(4, 12)}` as `0x${string}`
        if (id.toLowerCase() !== proquintToBytes4(name).toLowerCase()) {
          // a reservation for another name holds this page back only while it can still be claimed:
          // past 25 minutes (by the chain's clock) it is dead, so drop it rather than block every name
          const { timestamp: chainTime } = await publicClient.getBlock()
          if (cancelled) return
          if (chainTime > committedAt + BigInt(CONSTANTS.MAX_COMMITMENT_AGE)) { clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address); return }
          setPendingFound({ name: bytes4ToProquint(id), holder: `${chainId}:${address.toLowerCase()}` })
          return
        }
        setProquint(bytes4ToProquint(id))
        setYears(parseInt(pending.data.data.slice(2, 4), 16))
        // the form's recipient is restored only when it was someone else; the reveal itself reads the saved one
        const gift = pending.data.receiver && pending.data.receiver.toLowerCase() !== address.toLowerCase() ? pending.data.receiver : null
        setForOther(!!gift)
        setReceiver(gift ?? '')
        setResolvedReceiver(gift)
        setCommitmentData({ ...pending.data, timestamp: Number(committedAt) * 1000 })
        setCommitTxHash(pending.transactionHash)
        setCommitTxConfirmed(true)
        setStep('wait')
      } catch {
        // RPC unavailable; retain the saved intent for a later retry/reload.
      } finally {
        restoring.current = false
      }
    }
    void restore()
    return () => { cancelled = true; clearTimeout(again); restoring.current = false }
  }, [address, chainId, publicClient, step, name])

  // Record the *block* timestamp, not the browser's receipt-observation time.
  useEffect(() => {
    const committer = commitmentData?.wallet ?? address
    if (!isSuccess || step !== 'commit' || !commitmentData || commitTxConfirmed || !hash || !receipt || !committer || !publicClient) return
    let cancelled = false
    const confirm = async () => {
      try {
        const block = await publicClient.getBlock({ blockNumber: receipt.blockNumber })
        if (cancelled) return
        const updated = { ...commitmentData, timestamp: Number(block.timestamp) * 1000 }
        savePendingReveal(chainId, CONTRACTS.ProquintNFT, committer, {
          data: updated, transactionHash: hash,
        })
        setCommitmentData(updated)
        setCommitTxConfirmed(true)
        setCommitTxHash(hash)
        setStep('wait')
        setError(null)
      } catch {
        if (!cancelled) setError('Could not read the reservation’s block. Refresh the page and try again.')
      }
    }
    void confirm()
    return () => { cancelled = true }
  }, [isSuccess, step, commitmentData, commitTxConfirmed, hash, receipt, address, publicClient, chainId])

  // A send that failed, in the words libs/state/tx.ts uses everywhere else. Whatever the reason, the card
  // goes back to where the step can be taken again: never left on "Submitting…".
  useEffect(() => {
    if (!writeError) return
    const failed = txState({ isPending: false, isSuccess: false, writeError })
    setError(failed.kind === 'failed' ? failed.message : 'Could not send it. Try again.')
    if (step === 'commit') {
      setStep('setup')
      setCommitmentData(null)
      setCommitTxConfirmed(false)
    }
    if (step === 'register') {
      reset()
      setStep('wait')
    }
  }, [writeError, step, reset])

  useEffect(() => {
    if (!txError) return
    const failed = txState({ isPending: false, isSuccess: false, hash: hash ?? '0x', receiptError: txError })
    setError(failed.kind === 'failed' ? failed.message : 'The transaction failed.')
    if (step === 'commit') setStep('setup')
    if (step === 'register') {
      reset()
      setStep('wait')
    }
  }, [txError, step, reset]) // eslint-disable-line react-hooks/exhaustive-deps -- the hash only words the message

  // cancelled or replaced in the wallet: the step did not happen, so go back to where it can be taken again
  useEffect(() => {
    if (!replaced) return
    setError('That transaction was cancelled or replaced in your wallet, so this step did not happen.')
    if (step === 'commit') {
      const committer = commitmentData?.wallet ?? address
      if (committer) clearPendingReveal(chainId, CONTRACTS.ProquintNFT, committer)
      setStep('setup')
      setCommitmentData(null)
      setCommitTxConfirmed(false)
    }
    if (step === 'register') setStep('wait')
    reset()
  }, [replaced]) // eslint-disable-line react-hooks/exhaustive-deps -- acts once, when the replacement is seen

  useEffect(() => {
    const committer = commitmentData?.wallet ?? address
    if (step === 'register' && isSuccess && committer) {
      clearPendingReveal(chainId, CONTRACTS.ProquintNFT, committer)
    }
  }, [step, isSuccess, address, chainId, commitmentData])

  // Auto-hide error after 5 seconds
  useEffect(() => {
    if (error) {
      const timer = setTimeout(() => setError(null), 5000)
      return () => clearTimeout(timer)
    }
  }, [error])


  // A typed-but-unresolved receiver must not silently fall back to minting to self
  const receiverInvalid = forOther && !resolvedReceiver

  const handleCommit = async () => {
    if (!address || !proquint || !validateProquint(proquint) || premiumBlocked || consentBlocked || receiverInvalid) return
    // Never freeze a registration path while the availability read is still in flight.
    if (availability.status === 'loading') return
    // Nor while the saved reservation is still being looked up, or before this wallet's primary is known:
    // "no primary yet" and "not read yet" must not be taken for the same thing.
    if (restoring.current) return
    if (primaryTokenId === undefined || (primaryId && primaryExpiry === undefined)) {
      setError('Still reading this wallet’s primary name. Try again in a moment.')
      return
    }
    setError(null)
    reset()

    const proquintId = proquintToBytes4(proquint)

    // register()         — caller has NO primary, mints to self as primary
    // registerTo()  — mints a reserve (non-primary) token to `to`
    // registerPremium()  — premium-period re-registration, caller becomes primary
    const finalReceiver = (forOther && resolvedReceiver) || address
    const mintingToOther = finalReceiver.toLowerCase() !== address.toLowerCase()
    const isPremium = availability.status === 'premium'
    const isReserve = !isPremium && (hasPrimary || mintingToOther)

    // Commitment recipient:
    //   register(input)         → msg.sender
    //   registerTo → `to`; registerPremium is self-only → caller
    const commitmentRecipient = isReserve ? finalReceiver : address

    let commitment: CommitmentData
    setIsMining(true)
    try {
      if (!publicClient) throw new Error('No chain connection')
      const bits = await publicClient.readContract({
        address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI, functionName: 'commitmentBits',
      })
      commitment = await mineCommitment(
        years, proquintId, commitmentRecipient as `0x${string}`, CONTRACTS.ProquintNFT, chainId, address, Number(bits)
      )
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Could not compute the proof of work.')
      return
    } finally {
      setIsMining(false)
    }
    // the proof of work took a while: the page may be gone, or another wallet selected, and it was computed for this one
    if (!alive.current) return
    if (walletNow.current?.toLowerCase() !== address.toLowerCase()) {
      setError('The wallet changed while this was being prepared. Reserve again.')
      return
    }

    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: REGISTRAR_ABI,
      functionName: 'commit',
      args: [commitment.commitment],
      chainId,
    })

    const commitmentWithReceiver: CommitmentData = {
      ...commitment,
      receiver: finalReceiver as `0x${string}`,
      isReserve,
      isPremium,
      wallet: address,
      chainId,
      contract: CONTRACTS.ProquintNFT,
    }
    setCommitmentData(commitmentWithReceiver)
    setStep('commit')
  }

  const handleRegister = async () => {
    if (!commitmentData) return

    if (!publicClient || !address) return
    if (registering.current) return // the checks below take a moment: a second click must not send a second claim
    registering.current = true
    try {
      await sendClaim(commitmentData, address)
    } finally {
      registering.current = false
    }
  }

  const sendClaim = async (commitmentData: CommitmentData, address: `0x${string}`) => {
    if (!publicClient) return
    if (commitmentData.wallet?.toLowerCase() !== address.toLowerCase()
      || commitmentData.chainId !== chainId
      || commitmentData.contract?.toLowerCase() !== CONTRACTS.ProquintNFT.toLowerCase()) {
      setError('Switch back to the wallet and network used for this reservation.')
      return
    }
    // The contract, not the browser clock, decides the reveal window.
    let committedAt: bigint
    let chainTime: bigint
    try {
      committedAt = await publicClient.readContract({
        address: CONTRACTS.ProquintNFT, abi: REGISTRAR_ABI,
        functionName: 'commitments', args: [commitmentData.commitment],
      }) as bigint
      chainTime = (await publicClient.getBlock()).timestamp
    } catch {
      setError('Could not verify the reservation on-chain. Try again.')
      return
    }
    const { ready, expired } = committedAt === 0n
      ? { ready: false, expired: true }
      : {
          ready: chainTime >= committedAt + BigInt(CONSTANTS.MIN_COMMITMENT_AGE),
          expired: chainTime > committedAt + BigInt(CONSTANTS.MAX_COMMITMENT_AGE),
        }

    if (expired) {
      setError(committedAt === 0n
        ? 'This reservation is no longer on chain: it was used already, or never went through. Start again.'
        : 'The reservation expired after 25 minutes. Start again.')
      setStep('setup')
      setCommitmentData(null)
      setCommitTxConfirmed(false) // or the next reservation would never be seen to confirm
      setCommitTxHash(null)
      clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address)
      return
    }

    if (!ready) {
      setError(timeLeft > 0 ? `Claiming opens in ${timeLeft} seconds.` : 'The chain has not reached the opening time yet. Try again in a few seconds.')
      return
    }

    setError(null)
    reset()

    const storedReceiver = commitmentData.receiver || address

    if (commitmentData.isPremium) {
      // registerPremium(input) — payable, self-only: caller becomes owner and primary
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'registerPremium',
        args: [commitmentData.data],
        value: totalPrice,
        chainId,
      })
    } else if (commitmentData.isReserve) {
      // registerTo(input, to) — payable
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'registerTo',
        args: [commitmentData.data, storedReceiver as `0x${string}`],
        value: price,
        chainId,
      })
    } else {
      // register(input) — payable, mints as caller's primary
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'register',
        args: [commitmentData.data],
        value: price,
        chainId,
      })
    }

    setStep('register')
  }

  const isAvailable = availability.status === 'available'
  const isPremium = availability.status === 'premium'
  const canRegister = timeLeft === 0 && !!commitmentData


  // ───────── what it shows ─────────
  const NAME = (normalizedProquint ?? name).toLowerCase()
  const base = calculatePrice(1)
  const mintingTo = forOther && resolvedReceiver && address && resolvedReceiver.toLowerCase() !== address.toLowerCase() ? resolvedReceiver : null
  const becomesReserve = !isPremium && (hasPrimary || !!mintingTo)
  // once reserved, the commitment is the record of who gets it and as what
  const savedTo = commitmentData?.receiver && address && commitmentData.receiver.toLowerCase() !== address.toLowerCase() ? commitmentData.receiver : null
  const wentTo = commitmentData ? savedTo : mintingTo
  const wentAsReserve = commitmentData ? !!commitmentData.isReserve : becomesReserve
  const stepIndex = step === 'setup' ? 0 : step === 'commit' ? 1 : step === 'wait' ? 2 : 3
  // the one word for where the claim stands; everything below reads it
  const stage = claimStage({
    step, pendingElsewhere: !!pendingElsewhere, hasWallet: !!address, availabilityLoading: availability.status === 'loading',
    isMining, isPending, isConfirming, isSuccess, timeLeft,
  })
  const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`

  const roleText = isPremium
    ? 'This will be set as your primary name. Premium registrations cannot be sent to another address.'
    : mintingTo ? <>Sent to <span className="claim-addr">{mintingTo}</span> as a reserve name.</>
    : forOther && resolvedReceiver ? `That is your own wallet. ${hasPrimary ? 'Added as a reserve name.' : 'This will be set as your primary name.'}`
    : forOther ? 'Enter the recipient’s address or name.'
    : hasPrimary ? 'Added as a reserve name. You already have a primary name.'
    : 'This will be set as your primary name.'

  const yearsNote = years === 1
    ? `Renews at ${formatPrice(base)} ETH per year.`
    : `${years} years upfront costs ${formatPrice(price)} ETH. Renewing annually would total ${formatPrice(base * BigInt(years))} ETH.`

  const toggleFor = (other: boolean) => {
    setForOther(other)
    if (!other) { setReceiver(''); setResolvedReceiver(null) }
  }

  const reserveLabel = stage === 'connect' ? 'Connect wallet'
    : stage === 'checking' ? 'Checking availability…'
    : stage === 'mining' ? 'Computing proof of work…'
    : stage === 'reserve-wallet' ? 'Confirm in wallet'
    : `Reserve ${NAME}`

  const ring = Math.max(0, Math.min(1, timeLeft / CONSTANTS.MIN_COMMITMENT_AGE))

  // how claiming goes, beside the order: the four steps, and how far this claim has got
  const reached = stage === 'done' ? STEPS.length : stepIndex
  const how = (
    <aside className="card claim-how">
      <h2 className="np-h">How registration works</h2>
      <ol className="rail" aria-label="Registration steps">
        {STEPS.map(([label, note], i) => (
          <li key={label} className={i < reached ? 'past' : i === reached ? 'now' : 'next'}>
            <span className="rail-dot" aria-hidden="true" />
            <span className="rail-label">{label}</span>
            <span className="rail-note">{note}</span>
          </li>
        ))}
      </ol>
    </aside>
  )

  if (stage === 'elsewhere' && pendingElsewhere) {
    return (
      <section className="card claim" data-state={stage}>
        <p className="claim-lead">You have a pending reservation for <b>{pendingElsewhere.toLowerCase()}</b>. Complete or cancel it before starting another.</p>
        <button type="button" className="claim-go" onClick={() => navigate(`/${pendingElsewhere.toLowerCase()}`)}>Open {pendingElsewhere.toLowerCase()}</button>
        <button type="button" className="claim-text" onClick={() => { if (address) clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address); setPendingFound(null) }}>Discard that reservation</button>
      </section>
    )
  }

  if (stage === 'done') {
    return (
      <>
      {how}
      <section className="card claim claim-done" data-state={stage}>
        <span className="claim-check"><CheckIcon /></span>
        <p className="claim-title">{NAME} is {wentTo ? `sent to ${short(wentTo)}` : 'yours'}.</p>
        <p className="claim-lead">{wentTo ? 'Delivered as a reserve name.' : wentAsReserve ? 'Added as a reserve name. You can make it your primary at any time.' : 'Set as your primary name.'}</p>
        <div className="claim-row">
          <button type="button" className="claim-go" onClick={() => window.location.reload()}>View {NAME}</button>
          <TxRef hash={hash} className="claim-link" />
        </div>
      </section>
      </>
    )
  }

  return (
    <>
    {how}
    <section className="card claim" data-state={stage}>

      {step === 'setup' && (
        <>
          <h2 className="np-h">Register</h2>
          {isPremium && <p className="reg-lead">This name has lapsed. A premium applies and decreases daily until it reaches zero.</p>}

          <div className="stepper" role="group" aria-label="Years">
            <button type="button" className="stepper-b" onClick={() => setYears(Math.max(1, years - 1))} disabled={years <= 1 || isMining} aria-label="One year less">−</button>
            <div className="stepper-v"><b>{years}</b> year{years > 1 ? 's' : ''}</div>
            <button type="button" className="stepper-b" onClick={() => setYears(Math.min(CONSTANTS.MAX_YEARS, years + 1))} disabled={years >= CONSTANTS.MAX_YEARS || isMining} aria-label="One year more">+</button>
          </div>
          <p className="claim-hint">{yearsNote}</p>

          <div className="claim-field">
            <div className="seg" role="radiogroup" aria-label="Who it is for">
              <button type="button" role="radio" aria-checked={!forOther} className={!forOther ? 'on' : ''} disabled={isMining} onClick={() => toggleFor(false)}>My wallet</button>
              <button type="button" role="radio" aria-checked={forOther} className={forOther ? 'on' : ''} disabled={isPremium || isMining} onClick={() => toggleFor(true)}>Another address</button>
            </div>
            {forOther && (
              <div className="claim-to" inert={isMining}>
                <AddressInput
                  value={receiver}
                  onChange={setReceiver}
                  onResolvedChange={setResolvedReceiver}
                  placeholder="0x…, name.eth or cvcvc-cvcvc"
                  currentAddress={address}
                  showHelperText={false}
                />
              </div>
            )}
            <p className="claim-hint">{roleText}</p>
          </div>

          <dl className="bill">
            <div><dt>Registration · {years} year{years > 1 ? 's' : ''}</dt><dd>{formatPrice(price)} ETH</dd></div>
            {isPremium && <div><dt>Premium (today)</dt><dd>{formatPrice(premium)} ETH</dd></div>}
            <div><dt>Reservation</dt><dd>No fee (gas only)</dd></div>
            <div className="bill-total"><dt>Total</dt><dd>{formatPrice(totalPrice)} ETH <span>+ gas</span></dd></div>
          </dl>

          {premiumBlocked && (
            <p className="claim-warn">
              Clear your current primary name first. A premium registration is set as your primary.
              <button type="button" className="claim-text" onClick={() => clearTx.writeContract({ address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI, functionName: 'clearPrimary' })} disabled={clearTx.busy}>{clearTx.busy ? 'Clearing…' : 'Clear primary'}</button>
              {clearTx.state.kind === 'failed' && <span role="alert">{clearTx.state.message}</span>}
            </p>
          )}
          {consentBlocked && <p className="claim-warn">Premium registrations cannot be sent to another address.</p>}

          <button
            type="button"
            className="claim-go"
            onClick={() => (address ? handleCommit() : openConnectModal?.())}
            disabled={!!address && (!validateProquint(proquint) || !(isAvailable || isPremium) || premiumBlocked || consentBlocked || receiverInvalid || isMining || isPending || isConfirming)}
          >
            {reserveLabel}
          </button>
        </>
      )}

      {step === 'commit' && (
        <div className="claim-wait">
          <Knot size={128} />
          <p className="claim-title">{stage === 'reserve-wallet' ? 'Confirm in wallet' : stage === 'reserve-confirming' ? 'Reserving…' : 'Submitting…'}</p>
          <p className="claim-lead">{stage === 'reserve-wallet' ? `Reserves ${NAME} without revealing it. No fee beyond gas.` : 'Waiting for confirmation.'}</p>
          <div className="claim-row">
            <TxRef hash={hash} className="claim-link" />
            <button type="button" className="claim-text" onClick={() => { setStep('setup'); setCommitmentData(null); reset() }}>Cancel</button>
          </div>
        </div>
      )}

      {step === 'wait' && (
        <div className="claim-wait">
          {/* the knot ties itself as the reveal delay runs out: whole when the name can be claimed */}
          <Knot size={184} progress={1 - ring} />
          <p className="claim-count" aria-live="off">{timeLeft > 0 ? `${timeLeft}s` : 'Ready'}</p>
          <p className="claim-title">{stage === 'waiting' ? `${NAME} is reserved` : `${NAME} is ready to claim`}</p>
          <p className="claim-lead">{stage === 'waiting' ? 'Claiming opens 25 seconds after the reservation confirms. The delay prevents front-running.' : 'Complete the claim within 25 minutes of reserving.'}</p>
          {wentTo && <p className="claim-lead">Recipient: <span className="claim-addr">{wentTo}</span></p>}
          <button type="button" className="claim-go" onClick={handleRegister} disabled={!canRegister || isPending}>
            {stage === 'claim-wallet' ? 'Confirm in wallet' : `Claim for ${formatPrice(totalPrice)} ETH`}
          </button>
          <div className="claim-row">
            <TxRef hash={commitTxHash} label="Reservation" className="claim-link" />
            <button type="button" className="claim-text" onClick={() => { setStep('setup'); setCommitmentData(null); setCommitTxConfirmed(false); setCommitTxHash(null); if (address) clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address) }}>Start over</button>
          </div>
        </div>
      )}

      {step === 'register' && (
        <div className="claim-wait">
          <Knot size={128} />
          <p className="claim-title">{stage === 'claim-wallet' ? 'Confirm in wallet' : `Claiming ${NAME}…`}</p>
          <p className="claim-lead">{stage === 'claim-wallet' ? `Completes the registration of ${NAME}.` : 'Waiting for confirmation.'}</p>
          <div className="claim-row">
            <TxRef hash={hash} className="claim-link" />
            <button type="button" className="claim-text" onClick={() => { setStep('wait'); reset() }}>Back</button>
          </div>
        </div>
      )}

      {error && <p className="claim-error" role="alert">{error}<button type="button" className="claim-text" onClick={() => setError(null)} aria-label="Dismiss">×</button></p>}
    </section>
    </>
  )
}
