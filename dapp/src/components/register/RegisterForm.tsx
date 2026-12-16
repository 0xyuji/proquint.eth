import { useState, useEffect, useMemo } from 'react'
import { useAccount, useChainId, usePublicClient, useReadContract, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { RegistrationSetup } from './RegistrationSetup'
import { TransactionStatus } from './TransactionStatus'
import { CommitmentWaiting } from './CommitmentWaiting'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI, REGISTRAR_ABI } from '../../libs/abi/ERC721ABI'
import { validateProquint, proquintToBytes4, calculatePrice, bytes4ToProquint } from '../../libs/proquint'
import { mineCommitment, checkCommitmentAge, savePendingReveal, loadPendingReveal, clearPendingReveal, type CommitmentData } from '../../libs/commitment'
import { useAvailability } from '../../hooks/useAvailability'

type Step = 'setup' | 'commit' | 'wait' | 'register'

export function RegisterForm() {
  const { address } = useAccount()
  const chainId = useChainId()
  const publicClient = usePublicClient()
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
  const [isMining, setIsMining] = useState(false)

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
  const { data: receipt, isLoading: isConfirming, isSuccess, error: txError } = useWaitForTransactionReceipt({ hash })

  // Persist the hash as soon as the wallet submits; a reload during confirmation must not
  // lose the secret. Restoration only offers reveal after the commitment exists on-chain.
  useEffect(() => {
    if (step === 'commit' && hash && commitmentData && address) {
      savePendingReveal(chainId, CONTRACTS.ProquintNFT, address, {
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
  const { data: primaryTokenId } = useReadContract({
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
  const { data: receiverPrimaryTokenId } = useReadContract({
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

  // A premium registration assigns the caller's primary; gifts are reserves only once free.
  const mintingToOther = !!address && !!resolvedReceiver && resolvedReceiver.toLowerCase() !== address.toLowerCase()
  const consentBlocked = isPremiumEarly && mintingToOther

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

  // Restore only a confirmed, still-unconsumed commitment for this chain/deployment/wallet.
  useEffect(() => {
    if (!address || !publicClient || step !== 'setup') return
    const pending = loadPendingReveal(chainId, CONTRACTS.ProquintNFT, address)
    if (!pending) return
    let cancelled = false
    const restore = async () => {
      try {
        const committedAt = await publicClient.readContract({
          address: CONTRACTS.ProquintNFT, abi: REGISTRAR_ABI,
          functionName: 'commitments', args: [pending.data.commitment],
        }) as bigint
        if (cancelled || committedAt === 0n) return
        const id = `0x${pending.data.data.slice(4, 12)}` as `0x${string}`
        setProquint(bytes4ToProquint(id))
        setYears(parseInt(pending.data.data.slice(2, 4), 16))
        setResolvedReceiver(pending.data.receiver || address)
        setReceiver(pending.data.receiver || address)
        setCommitmentData({ ...pending.data, timestamp: Number(committedAt) * 1000 })
        setCommitTxHash(pending.transactionHash)
        setCommitTxConfirmed(true)
        setStep('wait')
      } catch {
        // RPC unavailable; retain the saved intent for a later retry/reload.
      }
    }
    void restore()
    return () => { cancelled = true }
  }, [address, chainId, publicClient, step])

  // Record the *block* timestamp, not the browser's receipt-observation time.
  useEffect(() => {
    if (!isSuccess || step !== 'commit' || !commitmentData || commitTxConfirmed || !hash || !receipt || !address || !publicClient) return
    let cancelled = false
    const confirm = async () => {
      try {
        const block = await publicClient.getBlock({ blockNumber: receipt.blockNumber })
        if (cancelled) return
        const updated = { ...commitmentData, timestamp: Number(block.timestamp) * 1000 }
        savePendingReveal(chainId, CONTRACTS.ProquintNFT, address, {
          data: updated, transactionHash: hash,
        })
        setCommitmentData(updated)
        setCommitTxConfirmed(true)
        setCommitTxHash(hash)
        setStep('wait')
        setError(null)
      } catch {
        if (!cancelled) setError('Unable to read the commit block. Retry after refreshing.')
      }
    }
    void confirm()
    return () => { cancelled = true }
  }, [isSuccess, step, commitmentData, commitTxConfirmed, hash, receipt, address, publicClient, chainId])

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
        }
      } else {
        setError('Transaction failed: ' + errorMsg.slice(0, 100))
      }
      if (step === 'register') {
        reset()
        setStep('wait')
      }
    }
  }, [writeError, step, reset])

  useEffect(() => {
    if (txError) {
      setError('Transaction failed: ' + txError.message.slice(0, 100))
      if (step === 'commit') setStep('setup')
      if (step === 'register') {
        reset()
        setStep('wait')
      }
    }
  }, [txError, step, reset])

  useEffect(() => {
    if (step === 'register' && isSuccess && address) {
      clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address)
    }
  }, [step, isSuccess, address, chainId])

  // Auto-hide error after 5 seconds
  useEffect(() => {
    if (error) {
      const timer = setTimeout(() => setError(null), 5000)
      return () => clearTimeout(timer)
    }
  }, [error])

  const resetToSetup = () => {
    if (address) clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address)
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

    // register()         — caller has NO primary, mints to self as primary
    // registerTo()  — mints a reserve (non-primary) token to `to`
    // registerPremium()  — premium-period re-registration, caller becomes primary
    const finalReceiver = resolvedReceiver || address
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
      setError(err instanceof Error ? err.message : 'Could not mine commitment')
      return
    } finally {
      setIsMining(false)
    }

    writeContract({
      address: CONTRACTS.ProquintNFT,
      abi: REGISTRAR_ABI,
      functionName: 'commit',
      args: [commitment.commitment],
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
    if (commitmentData.wallet?.toLowerCase() !== address.toLowerCase()
      || commitmentData.chainId !== chainId
      || commitmentData.contract?.toLowerCase() !== CONTRACTS.ProquintNFT.toLowerCase()) {
      setError('Switch back to the wallet and deployment used for this commitment.')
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
      setError('Cannot check the commitment on-chain. Please retry.')
      return
    }
    const { ready, expired } = committedAt === 0n
      ? { ready: false, expired: true }
      : {
          ready: chainTime >= committedAt + BigInt(CONSTANTS.MIN_COMMITMENT_AGE),
          expired: chainTime > committedAt + BigInt(CONSTANTS.MAX_COMMITMENT_AGE),
        }

    if (expired) {
      setError('Commitment expired (25 min limit). Please start over.')
      setStep('setup')
      setCommitmentData(null)
      clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address)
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
      // registerPremium(input) — payable, self-only: caller becomes owner and primary
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'registerPremium',
        args: [commitmentData.data],
        value: totalPrice,
      })
    } else if (commitmentData.isReserve) {
      // registerTo(input, to) — payable
      writeContract({
        address: CONTRACTS.ProquintNFT,
        abi: REGISTRAR_ABI,
        functionName: 'registerTo',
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
          isMining={isMining}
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
          onCancel={() => { setStep('setup'); setCommitmentData(null); setCommitTxConfirmed(false); setCommitTxHash(null); if (address) clearPendingReveal(chainId, CONTRACTS.ProquintNFT, address) }}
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
          onCancel={() => { setStep('wait'); reset() }}
          onViewName={proquint ? () => { window.location.href = `/${proquint}` } : undefined}
          onRegisterAnother={resetToSetup}
        />
      )}
    </div>
  )
}
