import { createContext } from 'react'
import type { CachedEvent } from '../libs/eventCache'

export interface EventIndexerContextValue {
  events: CachedEvent[]
  loading: boolean
  lastBlock: number
  refetch: () => void
}

export const EventIndexerContext = createContext<EventIndexerContextValue>({
  events: [],
  loading: false,
  lastBlock: 0,
  refetch: () => {},
})
