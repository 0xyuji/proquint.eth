import { useContext } from 'react'
import { EventIndexerContext, type EventIndexerContextValue } from './eventIndexerContextValue'

export function useEvents(): EventIndexerContextValue {
  return useContext(EventIndexerContext)
}
