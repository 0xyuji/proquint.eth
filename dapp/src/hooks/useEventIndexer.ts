import { useEffect, useState, useCallback, useRef } from 'react'
import { usePublicClient, useWatchContractEvent, useAccount } from 'wagmi'
import { type Log } from 'viem'
import { CONTRACTS } from '../libs/contracts'
import { PROQUINT_ABI, REGISTRAR_ABI } from '../libs/abi/ERC721ABI'
import {
  type CachedEvent,
  loadCachedEvents,
  saveCachedEvents,
  loadLastBlock,
  saveLastBlock,
  deduplicateEvents,
} from '../libs/eventCache'

/**
 * Parse a raw viem log into our CachedEvent format.
 * Handles indexed bytes4 (left-padded to bytes32 in topics) and bigint serialization.
 */
/** Decoded event args viem attaches to fetched/watched logs. */
type DecodedLog = Log & { args?: Record<string, unknown> }

function argsOf(log: Log): Record<string, unknown> | undefined {
  return (log as DecodedLog).args
}

function parseLog(log: Log, eventName: string): CachedEvent | null {
  if (!log.blockNumber || !log.transactionHash) return null
  const args: Record<string, string | number> = {}

  const rawArgs = argsOf(log)
  if (rawArgs) {
    for (const [key, val] of Object.entries(rawArgs)) {
      if (val === null || val === undefined) continue
      if (typeof val === 'bigint') {
        args[key] = val.toString()
      } else if (typeof val === 'number') {
        args[key] = String(val)
      } else if (typeof val === 'string') {
        // An indexed bytes4 can arrive as a raw bytes32 topic — left-aligned, so the
        // first 4 bytes are the value. Only applies to `id` (bytes32 args stay full).
        if (key === 'id' && val.startsWith('0x') && val.length === 66) {
          args[key] = `0x${val.slice(2, 10)}`
        } else {
          args[key] = val
        }
      } else {
        args[key] = String(val)
      }
    }
  }

  return {
    type: eventName as CachedEvent['type'],
    blockNumber: Number(log.blockNumber),
    transactionHash: log.transactionHash,
    logIndex: log.logIndex ?? 0,
    timestamp: 0, // Filled in by fetchEvents with the actual block timestamp
    args,
  }
}

/**
 * Token ids referenced by a set of cached events (Transfer.tokenId / Renewed.id).
 * Used to scope the unindexed `Renewed` feed to the user's own name history.
 */
function knownIdsFromEvents(events: CachedEvent[]): Set<bigint> {
  const ids = new Set<bigint>()
  for (const e of events) {
    const v = e.type === 'Transfer' ? e.args.tokenId : e.type === 'Renewed' ? e.args.id : undefined
    if (v === undefined) continue
    try {
      ids.add(BigInt(v))
    } catch {
      // Ignore malformed cached ids.
    }
  }
  return ids
}

/**
 * Client-side event indexer for the connected address.
 *
 * All events come from the single Proquint contract — the Registrar is an abstract
 * component merged into it: Transfer, PrimarySet, Renewed, Committed.
 *
 * - On mount: loads cached events from localStorage, fetches new events from lastBlock+1
 * - Live: watches for new Transfer/PrimarySet/Renewed events
 * - Persists to localStorage after each update
 */
export function useEventIndexer() {
  const { address, chainId } = useAccount()
  const client = usePublicClient()
  const [events, setEvents] = useState<CachedEvent[]>([])
  const [loading, setLoading] = useState(false)
  const [lastBlock, setLastBlock] = useState(0)
  const fetchedRef = useRef<string | null>(null)
  // tokenIds this address has ever sent or received — scopes the unindexed Renewed feed
  // to the user's own name history instead of every renewal network-wide
  const knownIdsRef = useRef<Set<bigint> | null>(null)

  // Persist events + lastBlock whenever they change
  const persist = useCallback(
    (evts: CachedEvent[], block: number) => {
      if (!address || !chainId) return
      saveCachedEvents(address, chainId, CONTRACTS.ProquintNFT, evts)
      saveLastBlock(address, chainId, CONTRACTS.ProquintNFT, block)
    },
    [address, chainId]
  )

  // Fetch historical events from chain
  const fetchEvents = useCallback(async () => {
    if (!address || !client || !chainId) return

    const fetchKey = `${chainId}_${CONTRACTS.ProquintNFT.toLowerCase()}_${address.toLowerCase()}`
    if (fetchedRef.current === fetchKey) return
    fetchedRef.current = fetchKey

    setLoading(true)

    const cached = loadCachedEvents(address, chainId, CONTRACTS.ProquintNFT)
    const cachedBlock = loadLastBlock(address, chainId, CONTRACTS.ProquintNFT)

    if (cached.length > 0) {
      setEvents(cached)
      setLastBlock(cachedBlock)
    }

    try {
      const fromBlock = cachedBlock > 0 ? BigInt(cachedBlock + 1) : 0n
      const currentBlock = await client.getBlockNumber()

      if (fromBlock > currentBlock) {
        setLoading(false)
        return
      }

      const transferEvent = {
        type: 'event',
        name: 'Transfer',
        inputs: [
          { name: 'from', type: 'address', indexed: true },
          { name: 'to', type: 'address', indexed: true },
          { name: 'tokenId', type: 'uint256', indexed: true },
        ],
      } as const

      // Registry events
      const [transfersFrom, transfersTo, primarySet] = await Promise.all([
        client.getLogs({
          address: CONTRACTS.ProquintNFT,
          event: transferEvent,
          args: { from: address },
          fromBlock,
          toBlock: currentBlock,
        }),
        client.getLogs({
          address: CONTRACTS.ProquintNFT,
          event: transferEvent,
          args: { to: address },
          fromBlock,
          toBlock: currentBlock,
        }),
        client.getLogs({
          address: CONTRACTS.ProquintNFT,
          event: {
            type: 'event',
            name: 'PrimarySet',
            inputs: [
              { name: 'owner', type: 'address', indexed: true },
              { name: 'tokenId', type: 'uint256', indexed: true },
            ],
          },
          args: { owner: address },
          fromBlock,
          toBlock: currentBlock,
        }),
      ])

      // Names this address has ever sent or received — Renewed isn't user-indexed,
      // so we keep only renewals for ids in the user's own history. Seed from the
      // cache: this fetch only covers [fromBlock, currentBlock], so rebuilding the
      // set from just the new logs would forget every previously-seen id (and purge
      // all cached renewals below). Also merge ids added by the live watcher since
      // the mount-time seed.
      const knownIds = knownIdsFromEvents(cached)
      for (const id of knownIdsRef.current ?? []) knownIds.add(id)
      for (const log of [...transfersFrom, ...transfersTo]) {
        const tid = argsOf(log)?.tokenId
        if (tid !== undefined) knownIds.add(BigInt(tid as bigint))
      }
      knownIdsRef.current = knownIds

      // Registrar events (Renewed + Committed live on the merged Proquint contract)
      const [renewed, committed] = await Promise.all([
        client.getLogs({
          address: CONTRACTS.ProquintNFT,
          event: {
            type: 'event',
            name: 'Renewed',
            inputs: [
              { name: 'id', type: 'bytes4', indexed: true },
              { name: 'newExpiry', type: 'uint64', indexed: false },
            ],
          },
          fromBlock,
          toBlock: currentBlock,
        }),
        client.getLogs({
          address: CONTRACTS.ProquintNFT,
          event: {
            type: 'event',
            name: 'Committed',
            inputs: [
              { name: 'commitment', type: 'bytes32', indexed: true },
              { name: 'committer', type: 'address', indexed: true },
            ],
          },
          args: { committer: address },
          fromBlock,
          toBlock: currentBlock,
        }),
      ])

      const newEvents: CachedEvent[] = []
      const blockTimestamps = new Map<number, number>()

      const getBlockTimestamp = async (blockNum: number): Promise<number> => {
        if (blockTimestamps.has(blockNum)) return blockTimestamps.get(blockNum)!
        const block = await client.getBlock({ blockNumber: BigInt(blockNum) })
        const ts = Number(block.timestamp)
        blockTimestamps.set(blockNum, ts)
        return ts
      }

      for (const log of [...transfersFrom, ...transfersTo]) {
        const parsed = parseLog(log, 'Transfer')
        if (parsed) {
          parsed.timestamp = await getBlockTimestamp(parsed.blockNumber)
          newEvents.push(parsed)
        }
      }
      for (const log of primarySet) {
        const parsed = parseLog(log, 'PrimarySet')
        if (parsed) {
          parsed.timestamp = await getBlockTimestamp(parsed.blockNumber)
          newEvents.push(parsed)
        }
      }
      for (const log of renewed) {
        const id = argsOf(log)?.id
        if (id === undefined || !knownIds.has(BigInt(id as `0x${string}`))) continue
        const parsed = parseLog(log, 'Renewed')
        if (parsed) {
          parsed.timestamp = await getBlockTimestamp(parsed.blockNumber)
          newEvents.push(parsed)
        }
      }
      for (const log of committed) {
        const parsed = parseLog(log, 'Committed')
        if (parsed) {
          parsed.timestamp = await getBlockTimestamp(parsed.blockNumber)
          newEvents.push(parsed)
        }
      }

      // Drop stale cached Renewed entries for ids outside the user's history
      const keptCached = cached.filter(
        (e) => e.type !== 'Renewed' || (e.args.id !== undefined && knownIds.has(BigInt(e.args.id)))
      )
      const merged = deduplicateEvents([...keptCached, ...newEvents])
      const newBlock = Number(currentBlock)

      setEvents(merged)
      setLastBlock(newBlock)
      persist(merged, newBlock)
    } catch (err) {
      console.error('[EventIndexer] fetch error:', err)
    } finally {
      setLoading(false)
    }
  }, [address, client, chainId, persist])

  // Fetch on mount / address change
  useEffect(() => {
    if (!address || !client || !chainId) {
      setEvents([])
      setLastBlock(0)
      fetchedRef.current = null
      knownIdsRef.current = null
      return
    }
    fetchedRef.current = null // reset so new address triggers fetch
    // Seed known ids from the cache immediately so the live Renewed watcher is
    // correctly scoped before the async fetch finishes.
    knownIdsRef.current = knownIdsFromEvents(loadCachedEvents(address, chainId, CONTRACTS.ProquintNFT))
    fetchEvents()
  }, [address, client, chainId, fetchEvents])

  // Live event watchers — append new events as they arrive
  const appendLiveEvent = useCallback(
    (eventName: string, logs: Log[]) => {
      if (!address || !chainId) return
      const newParsed: CachedEvent[] = []
      const now = Math.floor(Date.now() / 1000)

      for (const log of logs) {
        const parsed = parseLog(log, eventName)
        if (parsed) {
          parsed.timestamp = now
          newParsed.push(parsed)
        }
      }
      if (newParsed.length === 0) return

      setEvents((prev) => {
        const merged = deduplicateEvents([...prev, ...newParsed])
        const maxBlock = Math.max(...newParsed.map((e) => e.blockNumber), lastBlock)
        persist(merged, maxBlock)
        setLastBlock(maxBlock)
        return merged
      })
    },
    [address, chainId, lastBlock, persist]
  )

  useWatchContractEvent({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    eventName: 'Transfer',
    onLogs(logs) {
      const relevant = logs.filter((l) => {
        const from = l.args?.from?.toLowerCase()
        const to = l.args?.to?.toLowerCase()
        const addr = address?.toLowerCase()
        return from === addr || to === addr
      })
      for (const l of relevant) {
        const tid = l.args?.tokenId
        if (tid !== undefined) knownIdsRef.current?.add(BigInt(tid))
      }
      if (relevant.length > 0) appendLiveEvent('Transfer', relevant)
    },
  })

  useWatchContractEvent({
    address: CONTRACTS.ProquintNFT,
    abi: PROQUINT_ABI,
    eventName: 'PrimarySet',
    onLogs(logs) {
      const relevant = logs.filter((l) => l.args?.owner?.toLowerCase() === address?.toLowerCase())
      if (relevant.length > 0) appendLiveEvent('PrimarySet', relevant)
    },
  })

  useWatchContractEvent({
    address: CONTRACTS.ProquintNFT,
    abi: REGISTRAR_ABI,
    eventName: 'Renewed',
    onLogs(logs) {
      // Renewed isn't user-indexed — keep only renewals for ids in the user's history.
      // `knownIdsRef` is seeded from the cache on mount, so it's never null while a
      // wallet is connected; treat null as "no relevant renewals" rather than
      // appending every renewal network-wide.
      const known = knownIdsRef.current
      const relevant = known
        ? logs.filter((l) => l.args?.id !== undefined && known.has(BigInt(l.args.id)))
        : []
      if (relevant.length > 0) appendLiveEvent('Renewed', relevant)
    },
  })

  useWatchContractEvent({
    address: CONTRACTS.ProquintNFT,
    abi: REGISTRAR_ABI,
    eventName: 'Committed',
    args: { committer: address },
    onLogs(logs) {
      appendLiveEvent('Committed', logs)
    },
  })

  return {
    events,
    loading,
    lastBlock,
    refetch: () => {
      fetchedRef.current = null
      fetchEvents()
    },
  }
}
