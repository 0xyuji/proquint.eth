import { useEffect, useState } from 'react'
import { usePublicClient, useReadContract } from 'wagmi'
import { parseAbiItem } from 'viem'
import { CONTRACTS } from '../libs/contracts'
import { PROQUINT_ABI } from '../libs/abi/ERC721ABI'
import { bytes4ToProquint } from '../libs/proquint'

export interface ReserveItem {
  id: `0x${string}`       // bytes4 ID (0x + 8 hex chars)
  tokenId: bigint         // uint256 tokenId (= uint32 of id)
  proquint: string        // human-readable proquint
  expiry: bigint          // name registration expiry
  isPrimary: boolean      // whether this is the owner's primary
}

/**
 * Fetch all names currently owned by `address` — primary + reserves.
 *
 * Strategy:
 * 1. Scan Transfer logs where `to` = address (received) and `from` = address (sent/burned)
 * 2. Merge them in (block, logIndex) order and take the last `to` per tokenId — that is the
 *    current owner as far as events tell it (handles send-away-then-receive-back correctly)
 * 3. Verify current owner on-chain via ownerOf (events can be stale if logs were missed)
 * 4. Read expiry + primaryOf for display/classification
 */
export function useOwnedNames(address: `0x${string}` | undefined) {
  const client = usePublicClient()
  const [items, setItems] = useState<ReserveItem[]>([])
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const { data: balance } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'balanceOf',
    args: address ? [address] : undefined,
    query: { enabled: !!address },
  })

  const { data: primaryTokenId } = useReadContract({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    functionName: 'primaryOf',
    args: address ? [address] : undefined,
    query: { enabled: !!address },
  })

  useEffect(() => {
    if (!address || !client) {
      setItems([])
      return
    }

    const count = balance ? Number(balance) : 0
    if (count === 0) {
      setItems([])
      return
    }

    let cancelled = false

    async function fetchOwnedNames() {
      setLoading(true)
      setError(null)

      try {
        const transferEvent = parseAbiItem(
          'event Transfer(address indexed from, address indexed to, uint256 indexed tokenId)'
        )

        const [received, sent] = await Promise.all([
          client!.getLogs({
            address: CONTRACTS.ProquintNFT,
            event: transferEvent,
            args: { to: address },
            fromBlock: 0n,
            toBlock: 'latest',
          }),
          client!.getLogs({
            address: CONTRACTS.ProquintNFT,
            event: transferEvent,
            args: { from: address },
            fromBlock: 0n,
            toBlock: 'latest',
          }),
        ])

        // Compute current owner per token: merge both log directions, order by
        // (blockNumber, logIndex), and keep the last `to` per tokenId. A simple
        // received-minus-sent set is wrong — a token sent away and later received back
        // would be dropped before the on-chain ownerOf verification below.
        const lastOwner = new Map<string, { to: string; tokenId: bigint }>()
        const allLogs = [...received, ...sent].sort(
          (a, b) => Number((a.blockNumber ?? 0n) - (b.blockNumber ?? 0n)) || (a.logIndex ?? 0) - (b.logIndex ?? 0)
        )
        for (const log of allLogs) {
          if (log.args.tokenId === undefined || log.args.to === undefined) continue
          lastOwner.set(log.args.tokenId.toString(), {
            to: log.args.to as string,
            tokenId: log.args.tokenId,
          })
        }
        const candidates = [...lastOwner.values()].filter(
          (e) => e.to.toLowerCase() === address!.toLowerCase()
        )

        if (candidates.length === 0 || cancelled) {
          if (!cancelled) setItems([])
          setLoading(false)
          return
        }

        const primary = primaryTokenId && primaryTokenId !== '0x00000000'
          ? (primaryTokenId as string).toLowerCase()
          : null

        // Verify ownership on-chain + read expiry for each candidate
        const verified: ReserveItem[] = []
        for (const { tokenId } of candidates) {
          if (cancelled) break

          const [ownerResult, expiryResult] = await Promise.all([
            client!.readContract({
              address: CONTRACTS.ProquintNFT,
              abi: PROQUINT_ABI,
              functionName: 'ownerOf',
              args: [tokenId],
            }).catch(() => null),
            client!.readContract({
              address: CONTRACTS.ProquintNFT,
              abi: PROQUINT_ABI,
              functionName: 'expiry',
              args: [tokenId],
            }),
          ])

          const owner = ownerResult as `0x${string}` | null
          if (!owner || owner.toLowerCase() !== address!.toLowerCase()) continue

          const id = `0x${tokenId.toString(16).padStart(8, '0')}` as `0x${string}`
          let proquint: string = id
          try {
            proquint = bytes4ToProquint(id).toUpperCase()
          } catch {
            // fallback to hex
          }

          verified.push({
            id,
            tokenId,
            proquint,
            expiry: expiryResult as bigint,
            isPrimary: primary !== null && id.toLowerCase() === primary,
          })
        }

        // Sort: primary first, then by expiry ascending
        verified.sort((a, b) => {
          if (a.isPrimary !== b.isPrimary) return a.isPrimary ? -1 : 1
          return a.expiry < b.expiry ? -1 : 1
        })

        if (!cancelled) setItems(verified)
      } catch (err) {
        if (!cancelled) {
          setError(err instanceof Error ? err.message : 'Failed to fetch owned names')
          setItems([])
        }
      } finally {
        if (!cancelled) setLoading(false)
      }
    }

    fetchOwnedNames()
    return () => { cancelled = true }
  }, [address, client, balance, primaryTokenId])

  const reserveItems = items.filter((i) => !i.isPrimary)
  const primaryItem = items.find((i) => i.isPrimary) ?? null

  return {
    items,
    reserveItems,
    primaryItem,
    loading,
    error,
    ownedCount: balance ? Number(balance) : 0,
    reserveCount: reserveItems.length,
  }
}
