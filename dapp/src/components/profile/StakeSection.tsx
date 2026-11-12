import { useState } from 'react'
import { useAccount, useWriteContract, useWaitForTransactionReceipt } from 'wagmi'
import { STAKE_VAULT_ABI } from '../../libs/abi/StakeABI'
import { formatPrice } from '../../libs/proquint'
import { useStakeVault, useStakeValue } from '../../hooks/useStakeVault'

interface StakeSectionProps {
  nameId: `0x${string}`
  isOwner: boolean
  isActive: boolean
}

/**
 * Optional prepaid stake. When the deployment has no stake module (`stakeVault == 0`) this
 * renders nothing. The stake is the name's weight/reputation and funds renewals while it lasts.
 */
export function StakeSection({ nameId, isOwner, isActive }: StakeSectionProps) {
  const stakeVault = useStakeVault()
  const { value, refetch } = useStakeValue(stakeVault, nameId)
  const { address } = useAccount()
  const [amount, setAmount] = useState('0.02')
  const { writeContract, data: hash, isPending, reset } = useWriteContract()
  const { isLoading: isConfirming, isSuccess } = useWaitForTransactionReceipt({ hash })

  if (!stakeVault || stakeVault === '0x0000000000000000000000000000000000000000') return null

  const canStake = isOwner && isActive && address
  const run = (fn: 'deposit' | 'withdraw') => {
    if (fn === 'deposit') {
      writeContract({
        address: stakeVault,
        abi: STAKE_VAULT_ABI,
        functionName: 'deposit',
        args: [nameId],
        value: BigInt(Math.floor(Number(amount) * 1e18)),
      })
    } else {
      writeContract({
        address: stakeVault,
        abi: STAKE_VAULT_ABI,
        functionName: 'withdraw',
        args: [nameId, value],
      })
    }
    reset()
    refetch()
  }

  return (
    <div className="info-item" style={{ marginTop: '1.25rem' }}>
      <div className="info-label">
        Stake (weight)
        {value >= 365_000_000_000_000n && (
          <span style={{ color: 'var(--success)', marginLeft: '0.5rem' }}>· self-paying</span>
        )}
      </div>
      <div className="info-value">{formatPrice(value)} ETH</div>

      {canStake && (
        <div style={{ display: 'flex', gap: '0.5rem', marginTop: '0.6rem', alignItems: 'center' }}>
          <input
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
            style={{ width: '90px' }}
            aria-label="Stake amount in ETH"
          />
          <button onClick={() => run('deposit')} disabled={isPending || isConfirming}>
            {isPending || isConfirming ? '…' : 'Add stake'}
          </button>
          {value > 0n && (
            <button
              className="secondary"
              onClick={() => run('withdraw')}
              disabled={isPending || isConfirming}
            >
              Withdraw all
            </button>
          )}
        </div>
      )}

      {isSuccess && (
        <div style={{ marginTop: '0.4rem', fontSize: '0.8rem', color: 'var(--success)' }}>
          ✓ Stake updated
        </div>
      )}
    </div>
  )
}
