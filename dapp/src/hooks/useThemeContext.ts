import { useContext } from 'react'
import { ThemeContext, type ThemeContextValue } from './themeContextValue'

export function useThemeContext(): ThemeContextValue {
  return useContext(ThemeContext)
}
