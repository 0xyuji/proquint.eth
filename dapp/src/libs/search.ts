export type Query =
  | { kind: 'empty' }
  | { kind: 'name'; letters: string } // 0 to 10 letters, no dash
  | { kind: 'id'; id: `0x${string}` }
  | { kind: 'address'; target: string }
  | { kind: 'other' }

/** What a search box holds: a name (with or without its dash), a bytes4 ID, an address or ENS name, or none of those. */
export function readQuery(raw: string): Query {
  const q = raw.trim().toLowerCase()
  if (!q) return { kind: 'empty' }
  // an ENS name: nothing that would mean something else inside a URL (\ counts as / to a browser)
  if (/^0x[0-9a-f]{40}$/.test(q) || /^[^\s/?#\\%]+\.eth$/.test(q)) return { kind: 'address', target: q }
  if (/^0x[0-9a-f]{8}$/.test(q)) return { kind: 'id', id: q as `0x${string}` }
  if (/^0x[0-9a-f]*$/.test(q)) return { kind: 'other' }
  const letters = q.replace(/[\s-]/g, '')
  if (/^[a-z]{0,10}$/.test(letters)) return { kind: 'name', letters }
  return { kind: 'other' }
}
