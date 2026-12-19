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

  const primaryId = primaryTokenId && primaryTokenId !== '0x00000000'
    ? (primaryTokenId as `0x${string}`)
    : undefined
  const proquintName = primaryId ? bytes4ToProquint(primaryId).toLowerCase() : null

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
                  <button onClick={openConnectModal} type="button" className="chip">
                    <span className="dot" aria-hidden="true" />
                    Connect
                  </button>
                )
              }

              if (chain.unsupported) {
                return (
                  <button onClick={openChainModal} type="button" className="chip">
                    <span className="dot warn" aria-hidden="true" />
                    Wrong network
                  </button>
                )
              }

              return (
                <button onClick={openAccountModal} type="button" className="chip chip-account">
                  <Identicon address={account.address} proquintId={primaryId} size={22} />
                  <span className={proquintName ? 'chip-name' : 'chip-addr'}>
                    {proquintName ? proquintName : `${account.address.slice(0, 6)}…${account.address.slice(-4)}`}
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
