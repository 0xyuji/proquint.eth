import { useEffect, useRef } from 'react'
import { glyphField } from '../../libs/glyphField'

/**
 * What sits behind every page: a faint field of line glyphs that the pointer nudges gently aside.
 * Decoration only: hidden from assistive tech, never in the way of a click.
 */
export function GlyphBackdrop() {
  const ref = useRef<HTMLCanvasElement>(null)
  useEffect(() => {
    if (!ref.current) return
    const field = glyphField(ref.current)
    return () => field.destroy()
  }, [])
  return <canvas ref={ref} className="gx-field" aria-hidden="true" />
}
