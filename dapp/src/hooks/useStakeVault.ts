import { useReadContract } from 'wagmi'
import { CONTRACTS } from '../libs/contracts'
import { PROQUINT_ABI } from '../libs/abi/ERC721ABI'
import { STAKE_VAULT_ABI } from '../libs/abi/StakeABI'

/** The optional stake module address; `0x0` means the feature is disabled on this deployment. */
export function useStakeVault() {
  const { data: stakeVault } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'stakeVault',
  })
  return (stakeVault as `0x${string}` | undefined) ?? undefined
}

/** Per-ID stake value (ETH wei), enabled only when the module is configured. */
export function useStakeValue(stakeVault: `0x${string}` | undefined, nameId: `0x${string}` | undefined) {
  const enabled = !!stakeVault && stakeVault !== '0x0000000000000000000000000000000000000000' && !!nameId
  const { data: value, refetch } = useReadContract({
    address: stakeVault,
    abi: STAKE_VAULT_ABI,
    functionName: 'valueOf',
    args: nameId ? [nameId] : undefined,
    query: { enabled },
  })
  return { value: (value as bigint | undefined) ?? 0n, refetch, enabled }
}
