// A full-page backdrop of small line glyphs, behind every page: every glyph is a particle on a
// spring that the pointer nudges gently aside and that springs back; at rest one glyph in a hundred is
// re-rolled each frame. Kept calm on purpose: a small reach, a soft push, no ripples. The tone follows the theme's ink colour,
// and the band where the content sits is quieter, so text never has the field behind it at full strength.

/** Box-drawing strokes: light, even marks that sit quietly behind text. */
const GLYPHS = '─│╱╲┼╌╎'
const STRENGTH = 0.9
const MONO = 'ui-monospace, "SF Mono", Menlo, monospace'
const CELL = { w: 11, h: 18, font: `13px ${MONO}` }
const RADIUS = 70 // px, how far the pointer pushes: kept small so the field stays calm
const FPS = 45

type Cell = { hx: number; hy: number; ox: number; oy: number; vx: number; vy: number; ch: string; fade: number }

const rand = (s: string) => s[(Math.random() * s.length) | 0]

/** "r,g,b" of a CSS colour, read through the browser so any notation works. */
function rgbOf(color: string): string {
  const probe = document.createElement('canvas').getContext('2d')
  if (!probe) return '128,128,128'
  probe.fillStyle = color
  const hex = probe.fillStyle // normalised to #rrggbb
  const n = parseInt(hex.slice(1), 16)
  return Number.isNaN(n) ? '128,128,128' : `${(n >> 16) & 255},${(n >> 8) & 255},${n & 255}`
}

/** The content column is quieter: full strength at the sides, about a third in the middle. */
const quietMiddle = (hx: number, _hy: number, w: number) => {
  const half = Math.min(560, w * 0.42)
  const d = Math.abs(hx - w / 2)
  return 0.3 + 0.7 * Math.min(1, Math.max(0, (d - half * 0.55) / (half * 0.6)))
}

export function glyphField(canvas: HTMLCanvasElement): { destroy: () => void } {
  const ctx = canvas.getContext('2d')
  if (!ctx) return { destroy() {} }
  const still = window.matchMedia('(prefers-reduced-motion: reduce)').matches
  let cells: Cell[] = []
  let raf = 0
  let last = 0
  let rgb = '128,128,128'
  let rest = 0.085 // alpha at rest; light paper needs a touch more to show
  const ptr = { x: -9999, y: -9999, vx: 0, vy: 0, px: -9999, py: -9999, active: false }

  function readTone() {
    const css = getComputedStyle(document.documentElement)
    rgb = rgbOf(css.getPropertyValue('--ink').trim() || '#888')
    rest = document.documentElement.getAttribute('data-theme') === 'light' ? 0.115 : 0.085
  }

  function resize() {
    const dpr = Math.min(window.devicePixelRatio || 1, 2)
    const w = window.innerWidth
    const h = window.innerHeight
    canvas.width = w * dpr
    canvas.height = h * dpr
    canvas.style.width = `${w}px`
    canvas.style.height = `${h}px`
    ctx!.setTransform(dpr, 0, 0, dpr, 0, 0)
    ctx!.textBaseline = 'middle'
    ctx!.textAlign = 'center'
    const cols = Math.ceil(w / CELL.w)
    const rows = Math.ceil(h / CELL.h)
    // a cell that was there before keeps its glyph: a phone's address bar sliding away changes the height on
    // every scroll, and the whole field must not re-deal itself each time
    const was = new Map<number, string>()
    for (const c of cells) was.set(Math.round(c.hy / CELL.h) * 4096 + Math.round(c.hx / CELL.w), c.ch)
    const next: Cell[] = []
    for (let r = 0; r < rows; r++) {
      for (let c = 0; c < cols; c++) {
        const hx = c * CELL.w + CELL.w / 2
        const hy = r * CELL.h + CELL.h / 2
        const ch = was.get(Math.round(hy / CELL.h) * 4096 + Math.round(hx / CELL.w)) ?? rand(GLYPHS)
        next.push({ hx, hy, ox: 0, oy: 0, vx: 0, vy: 0, ch, fade: quietMiddle(hx, hy, w) })
      }
    }
    cells = next
    draw()
  }
  // a drag of the window edge fires many times a frame: one rebuild per frame is enough
  let sizing = 0
  const onResize = () => { cancelAnimationFrame(sizing); sizing = requestAnimationFrame(resize) }

  function physics() {
    if (ptr.px > -9000) {
      ptr.vx = ptr.vx * 0.5 + (ptr.x - ptr.px) * 0.5
      ptr.vy = ptr.vy * 0.5 + (ptr.y - ptr.py) * 0.5
    }
    ptr.px = ptr.x
    ptr.py = ptr.y

    const R2 = RADIUS * RADIUS
    for (const c of cells) {
      const x = c.hx + c.ox
      const y = c.hy + c.oy
      if (ptr.active) {
        const dx = x - ptr.x
        const dy = y - ptr.y
        const d2 = dx * dx + dy * dy
        if (d2 < R2 && d2 > 0.01) {
          const d = Math.sqrt(d2)
          const f = (1 - d / RADIUS) ** 2
          c.vx += (dx / d) * f * 1.1 + ptr.vx * f * 0.03 // a gentle nudge, barely swept along
          c.vy += (dy / d) * f * 1.1 + ptr.vy * f * 0.03
        }
      }
      c.vx = (c.vx - c.ox * 0.07) * 0.84 // the spring home, and its damping
      c.vy = (c.vy - c.oy * 0.07) * 0.84
      c.ox += c.vx
      c.oy += c.vy
    }
  }

  function draw() {
    ctx!.clearRect(0, 0, window.innerWidth, window.innerHeight)
    ctx!.font = CELL.font
    for (const c of cells) {
      const disp = Math.hypot(c.ox, c.oy)
      const speed = Math.hypot(c.vx, c.vy)
      const ch = c.ch
      const a = Math.min(0.22, rest + disp * 0.004 + speed * 0.01)
      ctx!.fillStyle = `rgba(${rgb},${(a * c.fade * STRENGTH).toFixed(3)})`
      ctx!.fillText(ch, c.hx + c.ox, c.hy + c.oy)
    }
  }

  function tick(now: number) {
    raf = requestAnimationFrame(tick)
    if (now - last < 1000 / FPS) return
    last = now
    physics()
    for (let i = 0; i < cells.length * 0.01; i++) {
      const c = cells[(Math.random() * cells.length) | 0]
      if (Math.abs(c.ox) + Math.abs(c.oy) < 1) c.ch = rand(GLYPHS) // only glyphs at rest
    }
    draw()
  }

  const onMove = (e: PointerEvent) => {
    if (ptr.px < -9000) { ptr.px = e.clientX; ptr.py = e.clientY }
    ptr.x = e.clientX
    ptr.y = e.clientY
    ptr.active = true
  }
  const onLeave = () => { ptr.active = false; ptr.vx = ptr.vy = 0 }
  // a finger that lifts is gone: without this the field stays pushed aside where it last touched
  const onUp = (e: PointerEvent) => { if (e.pointerType !== 'mouse') { onLeave(); ptr.px = ptr.py = -9999 } }
  const onVis = () => {
    cancelAnimationFrame(raf)
    if (!document.hidden && !still) raf = requestAnimationFrame(tick)
  }
  // the theme can change at any time: take its ink again
  const themeWatch = new MutationObserver(() => { readTone(); draw() })
  themeWatch.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme', 'style'] })

  readTone()
  resize()
  window.addEventListener('resize', onResize)
  if (!still) {
    window.addEventListener('pointermove', onMove, { passive: true })
    window.addEventListener('pointerup', onUp, { passive: true })
    window.addEventListener('pointercancel', onUp, { passive: true })
    document.addEventListener('pointerleave', onLeave)
    window.addEventListener('blur', onLeave)
    document.addEventListener('visibilitychange', onVis)
    raf = requestAnimationFrame(tick)
  }

  return {
    destroy() {
      cancelAnimationFrame(raf)
      themeWatch.disconnect()
      cancelAnimationFrame(sizing)
      window.removeEventListener('resize', onResize)
      window.removeEventListener('pointermove', onMove)
      window.removeEventListener('pointerup', onUp)
      window.removeEventListener('pointercancel', onUp)
      document.removeEventListener('pointerleave', onLeave)
      window.removeEventListener('blur', onLeave)
      document.removeEventListener('visibilitychange', onVis)
    },
  }
}
