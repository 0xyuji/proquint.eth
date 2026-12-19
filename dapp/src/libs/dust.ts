// Text blown to dust: each letter is sampled from its own shape into fragments that start exactly where the
// letter stands, so for an instant they are the letter, then are carried off to the right and a little upward,
// thinning out as they go. The real text is hidden as they leave (see .sbox-ghost-line.gone in search.css).

type Mote = { x: number; y: number; dx: number; dy: number; curl: number; t0: number; dur: number }

/** ms: by now every fragment has faded out */
export const DUST_GONE = 1150

export function dustField(canvas: HTMLCanvasElement): { scatter: (els: Iterable<HTMLElement>) => void; destroy: () => void } {
  const ctx = canvas.getContext('2d')
  if (!ctx) return { scatter() {}, destroy() {} }
  let motes: Mote[] = []
  let raf = 0
  let color = '#888'

  function fit() {
    const r = canvas.getBoundingClientRect()
    const dpr = Math.min(window.devicePixelRatio || 1, 2)
    const w = Math.round(r.width * dpr)
    const h = Math.round(r.height * dpr)
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h }
    ctx!.setTransform(dpr, 0, 0, dpr, 0, 0)
  }

  /** Break the letter in `el` into fragments, lying where it is drawn. */
  function shatter(el: HTMLElement, now: number, keep: number) {
    const ch = el.textContent ?? ''
    if (!ch.trim()) return
    const cs = getComputedStyle(el)
    color = cs.color
    const er = el.getBoundingClientRect()
    const cr = canvas.getBoundingClientRect()
    if (er.right < cr.left || er.left > cr.right) return // clipped out of the bar: nothing to see
    const PAD = 3
    const S = 2 // samples per CSS pixel
    const w = Math.ceil(er.width) + PAD * 2
    const h = Math.ceil(er.height)
    if (er.width <= 0 || h <= 0) return // not laid out: nothing to sample

    // draw the letter where the browser draws it: on its baseline, inside the line's half-leading
    const off = document.createElement('canvas')
    off.width = w * S
    off.height = h * S
    const o = off.getContext('2d', { willReadFrequently: true })
    if (!o) return
    o.scale(S, S)
    o.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`
    o.textBaseline = 'alphabetic'
    const m = o.measureText(ch)
    const asc = m.fontBoundingBoxAscent ?? m.actualBoundingBoxAscent
    const desc = m.fontBoundingBoxDescent ?? m.actualBoundingBoxDescent
    o.fillText(ch, PAD, (er.height - (asc + desc)) / 2 + asc)
    const px = o.getImageData(0, 0, off.width, off.height).data

    for (let y = 0; y < off.height; y++) {
      for (let x = 0; x < off.width; x++) {
        if (px[(y * off.width + x) * 4 + 3] < 110 || Math.random() > keep) continue
        const far = Math.random() ** 1.7 // most fragments stay near, a few travel
        motes.push({
          x: er.left - cr.left - PAD + x / S,
          y: er.top - cr.top + y / S,
          dx: 10 + far * 78,
          dy: -(2 + Math.random() * 20) * (0.35 + far) + (Math.random() - 0.5) * 8,
          curl: (Math.random() - 0.5) * 9,
          t0: now + Math.random() * 260, // the letter does not go in one piece: it crumbles
          dur: 520 + Math.random() * 360,
        })
      }
    }
  }

  /** Turn all these letters to dust, at once. */
  function scatter(els: Iterable<HTMLElement>) {
    fit()
    const list = [...els]
    const keep = list.length > 24 ? 0.4 : 0.62 // a long line needs fewer fragments a letter to read the same
    const now = performance.now()
    for (const el of list) shatter(el, now, keep)
    if (motes.length && !raf) raf = requestAnimationFrame(tick)
  }

  function tick(now: number) {
    ctx!.clearRect(0, 0, canvas.width, canvas.height)
    ctx!.fillStyle = color
    motes = motes.filter((p) => now < p.t0 + p.dur)
    for (const p of motes) {
      const k = Math.max(0, (now - p.t0) / p.dur) // 0 while it still stands in the letter
      const e = 1 - (1 - k) ** 3                    // thrown: quick at first, slowing as it spreads
      const bend = Math.sin(k * Math.PI) * p.curl
      ctx!.globalAlpha = (1 - k) ** 1.4
      const s = 0.8 + 0.5 * (1 - k)
      ctx!.fillRect(p.x + p.dx * e - s / 2, p.y + p.dy * e + bend - s / 2, s, s)
    }
    ctx!.globalAlpha = 1
    raf = motes.length ? requestAnimationFrame(tick) : 0
    if (!raf) ctx!.clearRect(0, 0, canvas.width, canvas.height)
  }

  return {
    scatter,
    destroy() { cancelAnimationFrame(raf); raf = 0; motes = []; ctx.clearRect(0, 0, canvas.width, canvas.height) },
  }
}
