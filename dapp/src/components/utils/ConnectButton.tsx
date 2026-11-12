import { ConnectButton as RainbowConnectButton } from '@rainbow-me/rainbowkit'
import { useAccount, useReadContract } from 'wagmi'
import { Identicon } from './Identicon'
import { CONTRACTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { bytes4ToProquint } from '../../libs/proquint'

export function ConnectButton() {
  const { address } = useAccount()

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
  const proquintName = primaryId ? bytes4ToProquint(primaryId).toUpperCase() : null

  return (
    <RainbowConnectButton.Custom>
      {({
        account,
        chain,
        openAccountModal,
        openChainModal,
        openConnectModal,
        authenticationStatus,
        mounted,
      }) => {
        const ready = mounted && authenticationStatus !== 'loading'
        const connected =
          ready &&
          account &&
          chain &&
          (!authenticationStatus || authenticationStatus === 'authenticated')

        return (
          <div
            {...(!ready && {
              'aria-hidden': true,
              style: {
                opacity: 0,
                pointerEvents: 'none',
                userSelect: 'none',
              },
            })}
          >
            {(() => {
              if (!connected) {
                return (
                  <button onClick={openConnectModal} type="button">
                    Connect
                  </button>
                )
              }

              if (chain.unsupported) {
                return (
                  <button onClick={openChainModal} type="button">
                    Network
                  </button>
                )
              }

              return (
                <button
                  onClick={openAccountModal}
                  type="button"
                  style={{ display: 'flex', alignItems: 'center', gap: '0.5rem', minWidth: 0, maxWidth: '100%' }}
                >
                  <Identicon address={account.address} proquintId={primaryId} size={24} />
                  <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', minWidth: 0 }}>
                    {proquintName ? proquintName.toUpperCase() : `${account.address.slice(0, 6)}...${account.address.slice(-4)}`}
                  </span>
                </button>
              )
            })()}
          </div>
        )
      }}
    </RainbowConnectButton.Custom>
  )
}
