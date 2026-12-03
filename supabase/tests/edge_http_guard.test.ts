// Run with: deno run -A supabase/tests/edge_http_guard.test.ts
// Tests the shared 'browser access and request limits' block (CORS allowlist, 16 KB body cap) that is copied into the
// payments, restaurant-bank, invite-user and geo Edge Functions. If you change that block, change it everywhere and re-run this.
// ---------- Browser access and request limits (security audit items 3.1 and 3.2) ----------
// CORS: only our own site(s) may read answers from a browser. Allowed origins = ALLOWED_ORIGIN (comma-separated) + SITE_URL
// + the live site + local dev servers. Every call STILL needs a signed-in user's bearer token (no cookies are used); this
// stops other websites' scripts from reading responses. "Vary: Origin" stops caches mixing answers between origins.
const CORS_ORIGINS = new Set(
  [...(Deno.env.get('ALLOWED_ORIGIN') ?? '').split(','), Deno.env.get('SITE_URL') ?? '',
    'https://restaurant-ordering-delivery.vercel.app', 'http://localhost:5173', 'http://127.0.0.1:5173', 'http://localhost:4173']
    .map((s) => s.trim().replace(/\/+$/, '')).filter(Boolean),
)
function withCors(req: Request, res: Response): Response {
  const headers = new Headers(res.headers)
  headers.append('Vary', 'Origin')
  const origin = req.headers.get('Origin')
  if (origin && CORS_ORIGINS.has(origin)) {
    headers.set('Access-Control-Allow-Origin', origin)
    headers.set('Access-Control-Allow-Headers', 'authorization, apikey, content-type, x-client-info')
    headers.set('Access-Control-Allow-Methods', 'POST, OPTIONS')
    headers.set('Access-Control-Max-Age', '600')
  }
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers })
}

// Request bodies here are tiny JSON objects. Anything bigger than 16 KB is refused before it is parsed (413).
const MAX_BODY_BYTES = 16 * 1024
const TOO_LARGE = 'too_large' as const
async function readJsonCapped(req: Request): Promise<Record<string, unknown> | null | typeof TOO_LARGE> {
  if (Number(req.headers.get('content-length') ?? 0) > MAX_BODY_BYTES) return TOO_LARGE
  const reader = req.body?.getReader()
  if (!reader) return null
  const chunks: Uint8Array[] = []
  let total = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    total += value.length
    if (total > MAX_BODY_BYTES) { await reader.cancel(); return TOO_LARGE }
    chunks.push(value)
  }
  const bytes = new Uint8Array(total)
  let at = 0
  for (const c of chunks) { bytes.set(c, at); at += c.length }
  try {
    const parsed = JSON.parse(new TextDecoder().decode(bytes))
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? (parsed as Record<string, unknown>) : null
  } catch {
    return null
  }
}

const ok = (n: string, c: boolean) => { console.log((c ? 'PASS ' : 'FAIL ') + n); if (!c) Deno.exitCode = 1 }
const base = (o?: string) => new Request('https://x.test/fn', { method: 'POST', headers: o ? { Origin: o } : {} })
const res = () => new Response('{}', { headers: { 'Content-Type': 'application/json' } })
let r = withCors(base('https://restaurant-ordering-delivery.vercel.app'), res())
ok('live site is allowed and echoed', r.headers.get('Access-Control-Allow-Origin') === 'https://restaurant-ordering-delivery.vercel.app')
ok('Vary: Origin always set', (r.headers.get('Vary') ?? '').includes('Origin'))
r = withCors(base('https://evil.example'), res())
ok('unknown origin gets NO allow-origin header', r.headers.get('Access-Control-Allow-Origin') === null && r.headers.get('Access-Control-Allow-Methods') === null)
ok('...but still has Vary', (r.headers.get('Vary') ?? '').includes('Origin'))
r = withCors(base('https://restaurant-ordering-delivery.vercel.app.evil.example'), res())
ok('look-alike origin is refused', r.headers.get('Access-Control-Allow-Origin') === null)
r = withCors(base(), res())
ok('no Origin header (server to server) gets none', r.headers.get('Access-Control-Allow-Origin') === null)
r = withCors(base('http://localhost:5173'), res())
ok('local dev server allowed', r.headers.get('Access-Control-Allow-Origin') === 'http://localhost:5173')
r = withCors(base('null'), res())
ok('the literal "null" origin is refused', r.headers.get('Access-Control-Allow-Origin') === null)
const post = (body: string, extra: Record<string, string> = {}) => new Request('https://x.test/fn', { method: 'POST', body, headers: extra })
ok('small JSON accepted', JSON.stringify(await readJsonCapped(post('{"a":1}'))) === '{"a":1}')
ok('array body rejected', (await readJsonCapped(post('[1]'))) === null)
ok('invalid JSON rejected', (await readJsonCapped(post('{bad'))) === null)
ok('empty body rejected', (await readJsonCapped(new Request('https://x.test/fn', { method: 'POST' }))) === null)
ok('17 KB body refused', (await readJsonCapped(post('{"a":"' + 'x'.repeat(17 * 1024) + '"}'))) === TOO_LARGE)
ok('declared content-length over 16 KB refused up front', (await readJsonCapped(post('{}', { 'content-length': '99999' }))) === TOO_LARGE)
ok('exactly-at-limit body accepted', (await readJsonCapped(post('{"a":"' + 'x'.repeat(16 * 1024 - 8) + '"}'))) !== TOO_LARGE)
