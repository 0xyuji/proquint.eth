/**
 * Client-side event cache backed by localStorage.
 * Stores per-address event logs and the last indexed block number
 * so the dapp only fetches new events on subsequent loads.
 */

const STORAGE_KEY_PREFIX = 'pq_events_'
const BLOCK_KEY_PREFIX = 'pq_lastblock_'

export interface CachedEvent {
  type: 'Transfer' | 'PrimarySet' | 'Renewed' | 'Committed'
  blockNumber: number
  transactionHash: string
  logIndex: number
  timestamp: number
  args: Record<string, string | number>
}

function storageKey(address: string, chainId: number, contract: string): string {
  return `${STORAGE_KEY_PREFIX}${chainId}_${contract.toLowerCase()}_${address.toLowerCase()}`
}

function blockKey(address: string, chainId: number, contract: string): string {
  return `${BLOCK_KEY_PREFIX}${chainId}_${contract.toLowerCase()}_${address.toLowerCase()}`
}

export function loadCachedEvents(address: string, chainId: number, contract: string): CachedEvent[] {
  try {
    const raw = localStorage.getItem(storageKey(address, chainId, contract))
    if (!raw) return []
    return JSON.parse(raw) as CachedEvent[]
  } catch {
    return []
  }
}

export function saveCachedEvents(address: string, chainId: number, contract: string, events: CachedEvent[]): void {
  try {
    localStorage.setItem(storageKey(address, chainId, contract), JSON.stringify(events))
  } catch {
    // localStorage full or unavailable — silently fail
  }
}

export function loadLastBlock(address: string, chainId: number, contract: string): number {
  try {
    const raw = localStorage.getItem(blockKey(address, chainId, contract))
    if (!raw) return 0
    return parseInt(raw, 10) || 0
  } catch {
    return 0
  }
}

export function saveLastBlock(address: string, chainId: number, contract: string, block: number): void {
  try {
    localStorage.setItem(blockKey(address, chainId, contract), String(block))
  } catch {
    // silently fail
  }
}

export function clearCache(address: string, chainId: number, contract: string): void {
  try {
    localStorage.removeItem(storageKey(address, chainId, contract))
    localStorage.removeItem(blockKey(address, chainId, contract))
  } catch {
    // silently fail
  }
}

/**
 * Deduplicate events by (transactionHash, logIndex, type).
 * Keeps the latest version of each event.
 * Note: Same tx can have multiple events of different types at different logIndexes.
 */
export function deduplicateEvents(events: CachedEvent[]): CachedEvent[] {
  const map = new Map<string, CachedEvent>()
  for (const e of events) {
    // Use tx hash + log index + type as key to allow multiple event types in same tx
    map.set(`${e.transactionHash}_${e.logIndex}_${e.type}`, e)
  }
  return [...map.values()].sort((a, b) => a.blockNumber - b.blockNumber || a.logIndex - b.logIndex)
}
