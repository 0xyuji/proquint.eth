import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import './index.css'
import '@rainbow-me/rainbowkit/styles.css'
import App from './App.tsx'
import { WagmiProvider } from 'wagmi'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { RainbowKitProvider, darkTheme, lightTheme } from '@rainbow-me/rainbowkit'
import { config } from './libs/wagmi.ts'
import { CustomAvatar } from './components/utils/CustomAvatar'
import { ThemeProvider } from './hooks/ThemeContext'
import { useThemeContext } from './hooks/useThemeContext'

const queryClient = new QueryClient()

// The wallet dialog wears the app's own palette, type and shapes (see index.css).
const FONT = "'Geist', system-ui, -apple-system, 'Segoe UI', sans-serif"
type Palette = { card: string; field: string; ink: string; mute: string; hair: string; hair2: string }

function dress<T extends ReturnType<typeof darkTheme>>(t: T, c: Palette): T {
  t.fonts.body = FONT
  t.radii.modal = '24px'
  t.radii.modalMobile = '24px'
  t.radii.actionButton = '999px'
  t.radii.connectButton = '999px'
  t.radii.menuButton = '16px'
  t.colors.modalBackground = c.card
  t.colors.modalBorder = c.hair
  t.colors.generalBorder = c.hair
  t.colors.generalBorderDim = c.hair
  t.colors.actionButtonBorder = c.hair
  t.colors.actionButtonSecondaryBackground = c.field
  t.colors.profileAction = c.field
  t.colors.profileActionHover = c.hair2
  t.colors.profileForeground = c.card
  t.colors.menuItemBackground = c.field
  t.colors.closeButton = c.mute
  t.colors.closeButtonBackground = c.field
  t.colors.connectButtonBackground = c.card
  t.colors.connectButtonInnerBackground = c.field
  t.colors.connectButtonText = c.ink
  t.colors.modalText = c.ink
  t.colors.modalTextSecondary = c.mute
  t.colors.modalTextDim = c.mute
  t.colors.modalBackdrop = 'rgba(0, 0, 0, .55)'
  return t
}

function buildDarkTheme() {
  return dress(
    darkTheme({ accentColor: '#E4E4E1', accentColorForeground: '#131417', borderRadius: 'large', overlayBlur: 'small' }),
    { card: '#1A1B1F', field: '#2A2B31', ink: '#E4E4E1', mute: '#9A9BA1', hair: 'rgba(228, 228, 225, .09)', hair2: 'rgba(228, 228, 225, .22)' },
  )
}

function buildLightTheme() {
  return dress(
    lightTheme({ accentColor: '#17181B', accentColorForeground: '#F1F1EF', borderRadius: 'large', overlayBlur: 'small' }),
    { card: '#F1F1EF', field: '#E9E9E7', ink: '#17181B', mute: '#5C5D62', hair: 'rgba(23, 24, 27, .10)', hair2: 'rgba(23, 24, 27, .24)' },
  )
}

const rkDark = buildDarkTheme()
const rkLight = buildLightTheme()

// Entry-point-only component; this module also mounts the root.
// eslint-disable-next-line react-refresh/only-export-components
function RainbowKitWrapper({ children }: { children: React.ReactNode }) {
  const { theme } = useThemeContext()
  return (
    <RainbowKitProvider avatar={CustomAvatar} theme={theme === 'dark' ? rkDark : rkLight}>
      {children}
    </RainbowKitProvider>
  )
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <ThemeProvider>
      <WagmiProvider config={config}>
        <QueryClientProvider client={queryClient}>
          <RainbowKitWrapper>
            <App />
          </RainbowKitWrapper>
        </QueryClientProvider>
      </WagmiProvider>
    </ThemeProvider>
  </StrictMode>,
)
