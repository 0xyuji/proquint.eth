import { useState, useEffect, useMemo } from 'react'
import { useAccount, useChainId, useReadContract, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { RegistrationSetup } from './RegistrationSetup'
import { TransactionStatus } from './TransactionStatus'
import { CommitmentWaiting } from './CommitmentWaiting'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI, REGISTRAR_ABI } from '../../libs/abi/ERC721ABI'
import { validateProquint, proquintToBytes4, calculatePrice, isTwin, bytes4ToProquint, generateRandomBytes } from '../../libs/proquint'
import { createCommitment, saveCommitment, checkCommitmentAge, type CommitmentData } from '../../libs/commitment'
import { useAvailability } from '../../hooks/useAvailability'

type Step = 'setup' | 'commit' | 'wait' | 'register'

export function RegisterForm() {
  const { address } = useAccount()
  const chainId = useChainId()
  const [proquint, setProquint] = useState('')
  const [years, setYears] = useState(1)
  const [receiver, setReceiver] = useState('')
  const [resolvedReceiver, setResolvedReceiver] = useState<string | null>(null)
  const [step, setStep] = useState<Step>('setup')
  const [commitmentData, setCommitmentData] = useState<CommitmentData | null>(null)
  const [timeLeft, setTimeLeft] = useState(0)
  const [commitTxConfirmed, setCommitTxConfirmed] = useState(false)
  const [commitTxHash, setCommitTxHash] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

  const normalizedId: `0x${string}` | null = (() => {
    try {
      return validateProquint(proquint) ? proquintToBytes4(proquint) : null
    } catch {
      return null
    }
  })()
  const normalizedProquint = normalizedId ? bytes4ToProquint(normalizedId).toUpperCase() : null

  const { availability } = useAvailability(proquint)
  const { writeContract, data: hash, isPending, error: writeError, reset } = useWriteContract()
  const { isLoading: isConfirming, isSuccess, error: txError } = useWaitForTransactionReceipt({ hash })

  // Price in wei based on years and twin status
  const price = useMemo(() => {
    if (!proquint || !validateProquint(proquint)) return 0n
    const proquintId = proquintToBytes4(proquint)
    return calculatePrice(years, isTwin(proquintId))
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

  // Caller primary (register() requires none; registerReserve() is used otherwise).
  // A pointer to a fully-dead name doesn't count — `_registerAsPrimary` auto-clears it.
  const { data: primaryTokenId } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: address ? [address] : undefined,
    query: { enabled: !!address },
  })

  const primaryId = primaryTokenId && BigInt(primaryTokenId as bigint) !== 0n
    ? (`0x${BigInt(primaryTokenId as bigint).toString(16).padStart(8, '0')}` as `0x${string}`)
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

  // Premium registration mints as the recipient's primary, so the recipient must not already
  // have a live one — `registerPremium` reverts `HasPrimary` otherwise. Check the actual
  // recipient (resolved receiver, or self when minting to self). Two pointers don't count:
  // a pointer to this same id (self re-registration auto-clears it, `p == tokenId`) and a
  // pointer to a fully-dead name (auto-cleared by the expiry gate).
  const isPremiumEarly = availability.status === 'premium'
  const finalReceiver = (resolvedReceiver || address) as `0x${string}` | undefined
  const { data: receiverPrimaryTokenId } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: finalReceiver ? [finalReceiver] : undefined,
    query: { enabled: isPremiumEarly && !!finalReceiver },
  })
  const receiverPrimaryId = receiverPrimaryTokenId !== undefined && BigInt(receiverPrimaryTokenId as bigint) !== 0n
    ? (`0x${BigInt(receiverPrimaryTokenId as bigint).toString(16).padStart(8, '0')}` as `0x${string}`)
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
    && receiverPrimaryId !== normalizedId
    && (receiverPrimaryExpiry === undefined || receiverPrimaryExpiry > 0n)
  const premiumBlocked = isPremiumEarly && !!finalReceiver && recipientHasPrimary

  // Any mint to someone else — `registerReserve` *or* `registerPremium` — requires that address
  // to have opted in (`setAcceptsReserves`), else the contract reverts `UnsolicitedReserve`.
  // `registerPremium` is the stricter case: it also points the recipient's primary at the name.
  const mintingToOther = !!address && !!resolvedReceiver && resolvedReceiver.toLowerCase() !== address.toLowerCase()
  const needsRecipientConsent = mintingToOther
  const { data: receiverAcceptsReserves } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'acceptsReserves',
    args: finalReceiver ? [finalReceiver] : undefined,
    query: { enabled: needsRecipientConsent && !!finalReceiver },
  })
  const consentBlocked = needsRecipientConsent && receiverAcceptsReserves !== true

  // Start timer only after commit tx is confirmed
  useEffect(() => {
    if (step === 'wait' && commitTxConfirmed && commitmentData) {
      const { waitTime } = checkCommitmentAge(commitmentData.timestamp)
      const initialTime = waitTime ? Math.ceil(waitTime / 1000) : 0
      setTimeLeft(initialTime)

      const interval = setInterval(() => {
        const { ready, waitTime } = checkCommitmentAge(commitmentData.timestamp)
        setTimeLeft(ready ? 0 : Math.ceil((waitTime || 0) / 1000))
      }, 100)

      return () => clearInterval(interval)
    }
  }, [step, commitTxConfirmed, commitmentData])

  // Handle commit tx confirmation
  useEffect(() => {
    if (isSuccess && step === 'commit' && commitmentData && !commitTxConfirmed && hash) {
      const confirmTime = Date.now()
      const updatedCommitment = { ...commitmentData, timestamp: confirmTime }
      setCommitmentData(updatedCommitment)
      setCommitTxConfirmed(true)
      setCommitTxHash(hash)
      setStep('wait')
      setError(null)
    }
  }, [isSuccess, step, commitmentData, commitTxConfirmed, hash])

  // Handle errors
  useEffect(() => {
    if (writeError) {
      const errorMsg = writeError.message
      if (errorMsg.includes('User rejected') || errorMsg.includes('user rejected')) {
        setError('Transaction rejected')
        if (step === 'commit') {
          setStep('setup')
          setCommitmentData(null)
          setCommitTxConfirmed(false)
        } else if (step === 'register') {
          setStep('wait')
        }
      } else {
        setError('Transaction failed: ' + errorMsg.slice(0, 100))
      }
    }
  }, [writeError, step])

  useEffect(() => {
    if (txError) {
      setError('Transaction failed: ' + txError.message.slice(0, 100))
      if (step === 'commit') setStep('setup')
    }
  }, [txError, step])

  // Auto-hide error after 5 seconds
  useEffect(() => {
    if (error) {
      const timer = setTimeout(() => setError(null), 5000)
      return () => clearTimeout(timer)
    }
  }, [error])

  const resetToSetup = () => {
    setStep('setup')
    setProquint('')
    setCommitmentData(null)
    setCommitTxConfirmed(false)
    setCommitTxHash(null)
    reset()
  }

  // A typed-but-unresolved receiver must not silently fall back to minting to self
  const receiverInvalid = !!receiver.trim() && !resolvedReceiver

  const handleCommit = async () => {
    if (!address || !proquint || !validateProquint(proquint) || premiumBlocked || consentBlocked || receiverInvalid) return
    // Never freeze a registration path while the availability read is still in flight.
    if (availability.status === 'loading') return
    setError(null)
    reset()

    const proquintId = proquintToBytes4(proquint)
    const secret = generateRandomBytes(27)

    // register()         — caller has NO primary, mints to self as primary
    // registerReserve()  — mints a reserve (non-primary) token to `to`
    // registerPremium()  — premium-period re-registration, mints as `to`'s primary
    const finalReceiver = resolvedReceiver || address
    const mintingToOther = finalReceiver.toLowerCase() !== address.toLowerCase()
    const isPremium = availability.status === 'premium'
    const isReserve = !isPremium && (hasPrimary || mintingToOther)

    // Commitment recipient:
    //   register(input)         → msg.sender
    //   registerReserve / premium → `to`
    const commitmentRecipient = isReserve || isPremium ? finalReceiver : address

    const commitment = createCommitment(
      years,
      proquintId,
      secret,
      commitmentRecipient as `0x${string}`,
      CONTRACTS.ProquintNFT,
      chainId
    )

    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: REGISTRAR_ABI,
      functionName: 'commit',
      args: [commitment.commitment],
      value: CONSTANTS.COMMIT_FEE,
    })

    const commitmentWithReceiver: CommitmentData = {
      ...commitment,
      receiver: finalReceiver as `0x${string}`,
      isReserve,
      isPremium,
    }
    saveCommitment(commitment.commitment, commitmentWithReceiver)
    setCommitmentData(commitmentWithReceiver)
    setStep('commit')
  }

  const handleRegister = async () => {
    if (!commitmentData) return

    const { ready, expired } = checkCommitmentAge(commitmentData.timestamp)

    if (expired) {
      setError('Commitment expired (25 min limit). Please start over.')
      setStep('setup')
      setCommitmentData(null)
      return
    }

    if (!ready) {
      setError(`Please wait ${timeLeft} more seconds`)
      return
    }

    setError(null)
    reset()

    const storedReceiver = commitmentData.receiver || address

    if (commitmentData.isPremium) {
      // registerPremium(input, to) — payable: base price + decaying premium surcharge
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'registerPremium',
        args: [commitmentData.data, storedReceiver as `0x${string}`],
        value: totalPrice,
      })
    } else if (commitmentData.isReserve) {
      // registerReserve(input, to) — payable
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'registerReserve',
        args: [commitmentData.data, storedReceiver as `0x${string}`],
        value: price,
      })
    } else {
      // register(input) — payable, mints as caller's primary
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'register',
        args: [commitmentData.data],
        value: price,
      })
    }

    setStep('register')
  }

  const isAvailable = availability.status === 'available'
  const isPremium = availability.status === 'premium'
  const canRegister = timeLeft === 0 && !!commitmentData

  return (
    <div className="container">
      {error && (
        <div style={{
          position: 'fixed',
          bottom: '2rem',
          right: '2rem',
          padding: '1rem 1.5rem',
          backgroundColor: 'var(--surface)',
          border: '1px solid var(--danger)',
          borderRadius: '6px',
          color: 'var(--danger)',
          boxShadow: '0 4px 16px rgba(0,0,0,0.4)',
          zIndex: 1000,
          maxWidth: '400px',
          display: 'flex',
          alignItems: 'center',
          gap: '1rem'
        }}>
          <span style={{ flex: 1 }}>{error}</span>
          <button
            onClick={() => setError(null)}
            style={{
              background: 'none',
              border: 'none',
              color: 'var(--danger)',
              cursor: 'pointer',
              fontSize: '1.25rem',
              padding: '0',
              lineHeight: 1
            }}
          >
            ×
          </button>
        </div>
      )}
      {step === 'setup' && (
        <RegistrationSetup
          proquint={proquint}
          setProquint={setProquint}
          years={years}
          setYears={setYears}
          receiver={receiver}
          setReceiver={setReceiver}
          onResolvedReceiverChange={setResolvedReceiver}
          address={address}
          price={totalPrice}
          normalizedProquint={normalizedProquint}
          normalizedId={normalizedId}
          isAvailable={isAvailable || isPremium}
          canCommit={validateProquint(proquint) && (isAvailable || isPremium) && !premiumBlocked && !consentBlocked && !receiverInvalid}
          isPending={isPending}
          isConfirming={isConfirming}
          onCommit={handleCommit}
          hasPrimary={hasPrimary}
          isPremium={isPremium}
          premiumBlocked={premiumBlocked}
          consentBlocked={consentBlocked}
        />
      )}

      {step === 'commit' && (
        <TransactionStatus
          step="commit"
          isConfirming={isConfirming}
          isSuccess={isSuccess}
          proquint={proquint}
          normalizedId={normalizedId}
          price={totalPrice}
          years={years}
          receiverAddress={resolvedReceiver && resolvedReceiver !== address ? resolvedReceiver : undefined}
          receiverInput={receiver}
          userAddress={address}
          onCancel={() => { setStep('setup'); setCommitmentData(null); }}
        />
      )}

      {step === 'wait' && (
        <CommitmentWaiting
          proquint={proquint}
          normalizedId={normalizedId}
          price={totalPrice}
          years={years}
          timeLeft={timeLeft}
          canRegister={canRegister}
          isPending={isPending}
          commitTxHash={commitTxHash}
          receiverAddress={resolvedReceiver && resolvedReceiver !== address ? resolvedReceiver : undefined}
          receiverInput={receiver}
          userAddress={address}
          onRegister={handleRegister}
          onCancel={() => { setStep('setup'); setCommitmentData(null); setCommitTxConfirmed(false); setCommitTxHash(null); }}
        />
      )}

      {step === 'register' && (
        <TransactionStatus
          step="register"
          isConfirming={isConfirming}
          isSuccess={isSuccess}
          proquint={proquint}
          normalizedId={normalizedId}
          price={totalPrice}
          years={years}
          receiverAddress={resolvedReceiver && resolvedReceiver !== address ? resolvedReceiver : undefined}
          receiverInput={receiver}
          userAddress={address}
          onCancel={() => { setStep('setup'); setCommitmentData(null); setCommitTxConfirmed(false); }}
          onViewName={proquint ? () => { window.location.href = `/${proquint}` } : undefined}
          onRegisterAnother={resetToSetup}
        />
      )}
    </div>
  )
}
