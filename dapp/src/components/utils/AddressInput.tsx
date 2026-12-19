import { useState, useEffect, useMemo, useRef } from 'react'
import { usePublicClient } from 'wagmi'
import { normalize } from 'viem/ens'
import { mainnet } from 'wagmi/chains'
import { createPublicClient, http } from 'viem'
import { proquintToBytes4, isValidCVCVC } from '../../libs/proquint'
import { CONTRACTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'

interface AddressInputProps {
  value: string
  onChange: (value: string) => void
  placeholder?: string
  currentAddress?: string
  showHelperText?: boolean
  onResolvedChange?: (resolved: string | null) => void
  showResolvedSummary?: boolean
  styleOverrides?: React.CSSProperties
}

export function AddressInput({ value, onChange, placeholder, currentAddress, showHelperText = true, onResolvedChange, showResolvedSummary = true, styleOverrides }: AddressInputProps) {
  const [resolving, setResolving] = useState(false)
  const [resolvedAddress, setResolvedAddress] = useState<string | null>(null)
  const [resolveError, setResolveError] = useState<string | null>(null)
  const localClient = usePublicClient()
  const inputVersion = useRef(0)

  // Create mainnet client for ENS resolution - memoize to prevent recreation
  const mainnetClient = useMemo(() => createPublicClient({
    chain: mainnet,
    transport: http()
  }), [])

  useEffect(() => {
    let cancelled = false
    const version = inputVersion.current
    // a lookup that fails takes back whatever address an earlier one reported
    const fail = (message: string) => {
      setResolveError(message)
      setResolvedAddress(null)
      if (onResolvedChange) onResolvedChange(null)
    }
    const resolveInput = async () => {
      if (!value) {
        setResolvedAddress(null)
        setResolveError(null)
        if (onResolvedChange) onResolvedChange(null)
        return
      }

      // A raw address needs no lookup — resolve it to itself
      if (value.startsWith('0x')) {
        const r = /^0x[0-9a-fA-F]{40}$/.test(value) ? value : null
        setResolvedAddress(r)
        setResolveError(null)
        if (onResolvedChange) onResolvedChange(r)
        return
      }

      setResolving(true)
      setResolveError(null)

      try {
        // Check if it's a proquint name (format: CVCVC-CVCVC)
        if (value.includes('-') && value.length === 11) {
          try {
            // decoding does not check the letters: a mistyped name would decode to some other name's ID,
            // and the transfer would go to whoever holds that one
            if (!isValidCVCVC(value.toLowerCase())) throw new Error('not a name')
            const proquintId = proquintToBytes4(value.toLowerCase())
            // Get owner of this proquint ID
            const owner = await localClient?.readContract({
              address: CONTRACTS.ProquintNFT,
              abi: PROQUINT_ABI,
              functionName: 'ownerOfId',
              args: [proquintId],
            })
            if (cancelled || version !== inputVersion.current) return
            
            if (owner && owner !== '0x0000000000000000000000000000000000000000') {
              setResolvedAddress(owner as string)
              if (onResolvedChange) onResolvedChange(owner as string)
              setResolving(false)
              return
            } else {
              fail('Proquint name not registered')
            }
          } catch {
            if (cancelled || version !== inputVersion.current) return
            fail('Invalid proquint name')
          }
        }

        // Try ENS resolution
        if (value.endsWith('.eth')) {
          try {
            const ensAddress = await mainnetClient.getEnsAddress({
              name: normalize(value),
            })
            if (cancelled || version !== inputVersion.current) return
            
            if (ensAddress) {
              setResolvedAddress(ensAddress)
              if (onResolvedChange) onResolvedChange(ensAddress)
            } else {
              fail('That ENS name has no address set')
            }
          } catch {
            if (cancelled || version !== inputVersion.current) return
            fail('Invalid ENS name')
          }
        }
      } catch (err) {
        console.error('Resolution error:', err)
        fail('Failed to resolve')
      }

      setResolving(false)
    }

    const timer = setTimeout(resolveInput, 500)
    return () => { cancelled = true; clearTimeout(timer) }
  }, [value, localClient, mainnetClient, onResolvedChange])

  const handleChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    const newValue = e.target.value
    inputVersion.current++
    setResolvedAddress(null)
    setResolveError(null)
    setResolving(false)
    onResolvedChange?.(null)
    onChange(newValue)
  }

  // Use resolved address if available, otherwise use input value
  const effectiveValue = resolvedAddress || value

  return (
    <div>
      <div className="addr-field">
        <input
          type="text"
          value={value}
          onChange={handleChange}
          placeholder={placeholder || '0x…, name.eth or babab-babab'}
          style={styleOverrides}
        />
        {resolving && (
          <div className="addr-busy">Resolving…</div>
        )}
      </div>
      {resolvedAddress && showResolvedSummary && (
        <div className="addr-note ok">Resolves to <span className="mono">{resolvedAddress.slice(0, 6)}…{resolvedAddress.slice(-4)}</span></div>
      )}
      {resolveError && (
        <div className="addr-note bad">{resolveError}</div>
      )}
      {showHelperText && (
        <div className="addr-note">
          {effectiveValue && effectiveValue !== currentAddress ? 'It goes to another address.' : 'Leave empty to send it to your own address.'}
        </div>
      )}
    </div>
  )
}
