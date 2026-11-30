import { type ReactNode } from 'react'
import { useEventIndexer } from './useEventIndexer'
import { EventIndexerContext } from './eventIndexerContextValue'

export function EventIndexerProvider({ children }: { children: ReactNode }) {
  const indexer = useEventIndexer()
  return (
    <EventIndexerContext.Provider value={indexer}>
      {children}
    </EventIndexerContext.Provider>
  )
}
