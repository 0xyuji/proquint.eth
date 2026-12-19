import { useEffect, useRef } from 'react'
import { createPortal } from 'react-dom'
import './modal.css'

const FOCUSABLE = 'a[href], button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), summary, [tabindex]:not([tabindex="-1"])'

/**
 * The one dialog every action uses: a card over a dimmed page, a title, a close button, and Escape or a click
 * outside to leave. While `locked` (the wallet is being asked) none of the three closes it. On a phone it
 * rises from the bottom.
 *
 * It is drawn as the last child of the app's root (.app), not where it is called from, so that it covers the
 * top bar and the phone's tab bar too and still takes the app's styles. Focus moves into it, stays in it, and goes back to what opened it.
 */
export function Sheet({ title, label, kicker, onClose, locked = false, children, state }: {
  title: React.ReactNode
  /** The dialog's name for a screen reader, when the title is not plain text. */
  label?: string
  /** Where its transaction stands (libs/state/tx.ts), put on the dialog as data-state. */
  state?: string
  kicker?: string
  onClose: () => void
  locked?: boolean
  children: React.ReactNode
}) {
  const card = useRef<HTMLDivElement>(null)

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      // another dialog opened over this one (the wallet picker) has the keyboard, not this. Asked on the way
      // down (capture), before that dialog reacts to the same key and takes itself off the page.
      const dialogs = document.querySelectorAll('[role="dialog"]')
      if (dialogs.length && dialogs[dialogs.length - 1] !== card.current) return
      if (e.key === 'Escape' && !locked) { onClose(); return }
      if (e.key !== 'Tab' || !card.current) return
      // Tab goes round inside the dialog
      const stops = [...card.current.querySelectorAll<HTMLElement>(FOCUSABLE)].filter((el) => el.offsetParent !== null)
      if (stops.length === 0) { e.preventDefault(); return }
      const first = stops[0], last = stops[stops.length - 1]
      const at = document.activeElement
      if (e.shiftKey && (at === first || at === card.current)) { e.preventDefault(); last.focus() }
      else if (!e.shiftKey && at === last) { e.preventDefault(); first.focus() }
      else if (!card.current.contains(at)) { e.preventDefault(); first.focus() }
    }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  }, [onClose, locked])

  // move focus into the dialog, keep the page behind it still, and give focus back on the way out
  useEffect(() => {
    const opener = document.activeElement instanceof HTMLElement ? document.activeElement : null
    card.current?.focus()
    const prev = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => { document.body.style.overflow = prev; if (opener?.isConnected) opener.focus() }
  }, [])

  const name = label ?? (typeof title === 'string' ? (kicker ? `${kicker}: ${title}` : title) : kicker)
  return createPortal(
    <div className="sheet-bg" onMouseDown={(e) => { if (e.target === e.currentTarget && !locked) onClose() }}>
      <div className="sheet" data-state={state} role="dialog" aria-modal="true" aria-label={name} ref={card} tabIndex={-1}>
        <div className="sheet-h">
          <div>
            {kicker && <div className="sheet-k">{kicker}</div>}
            <h2 className="sheet-t">{title}</h2>
          </div>
          <button type="button" className="sheet-x" onClick={onClose} disabled={locked} aria-label="Close">×</button>
        </div>
        {children}
      </div>
    </div>,
    // inside .app, so the app's own button and field styles still reach it
    document.querySelector('.app') ?? document.body,
  )
}
