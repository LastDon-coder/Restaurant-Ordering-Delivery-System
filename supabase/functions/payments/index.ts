// Paystack payments for signed-in users: POST /payments/initialize, /payments/verify, /payments/refund (admin).
// WHY an Edge Function: the Paystack SECRET key must never reach a browser, and only the server may decide an
// order is paid. All state changes go through service-role-only SQL functions (migration 007), which re-check
// ownership, amount and currency. Prices are never read from the request.
import { createClient } from 'npm:@supabase/supabase-js@2'

const PAYSTACK = 'https://api.paystack.co'
// ALLOWED_ORIGIN may list several site addresses, comma-separated (e.g. the live site and http://localhost:5173).
// The first one is the default. Links we create (payment return page, invite page) point back to the site that
// made the request, but only if it is in the list. Browser access (CORS) uses the same list, see withCors below.
const ORIGINS = (Deno.env.get('ALLOWED_ORIGIN') ?? 'http://localhost:5173').split(',').map((s) => s.trim().replace(/\/+$/, '')).filter(Boolean)
const ORIGIN = ORIGINS[0]
const pickOrigin = (req: Request) => {
  const o = req.headers.get('Origin')
  return o && ORIGINS.includes(o) ? o : ORIGIN
}
const REF_RE = /^ORD-\d{1,10}-[a-f0-9]{16}$/

const secretKeys = Deno.env.get('SUPABASE_SECRET_KEYS')
const serviceKey = secretKeys ? JSON.parse(secretKeys)['default'] : Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const admin = createClient(Deno.env.get('SUPABASE_URL')!, serviceKey, {
  auth: { persistSession: false, autoRefreshToken: false },
})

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

// Rate limit (same table the geo function uses, public.geo_hit). Fails CLOSED: no limiter, no request.
// WHY the platform's edge address first: cf-connecting-ip is set by the edge and cannot be forged by a caller.
function clientIp(req: Request): string {
  const cf = req.headers.get('cf-connecting-ip')
  if (cf) return cf.trim().slice(0, 60)
  const hops = (req.headers.get('x-forwarded-for') ?? '').split(',').map((s) => s.trim()).filter(Boolean)
  return (hops[hops.length - 1] ?? 'unknown').slice(0, 60)
}
async function allow(key: string, limit: number, windowSeconds: number): Promise<boolean | null> {
  const { data, error } = await admin.rpc('geo_hit', { p_key: key, p_limit: limit, p_window_seconds: windowSeconds })
  if (error) { console.error('rate limiter unavailable', error.code); return null }
  return data === true
}
const TOO_MANY = 'Too many requests. Please wait a minute and try again.'

function respond(status: number, message: string, data: unknown = null) {
  return new Response(JSON.stringify({ success: status < 400, message, data }), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

// Postgres error codes raised by our SQL functions -> HTTP status.
const PG_STATUS: Record<string, number> = { '28000': 401, '42501': 403, P0002: 404, '22023': 400, '55000': 409 }
function dbError(e: { code?: string; message?: string }) {
  const status = PG_STATUS[e.code ?? '']
  if (status) return respond(status, e.message ?? 'Request failed')
  console.error('database error', e.code, e.message)
  return respond(500, 'Something went wrong. Please try again.')
}

async function paystack(path: string, init: RequestInit = {}) {
  const key = Deno.env.get('PAYSTACK_SECRET_KEY')
  if (!key) throw new Error('PAYSTACK_SECRET_KEY is not set')
  return await fetch(PAYSTACK + path, {
    ...init,
    signal: AbortSignal.timeout(15000),
    headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
  })
}

async function currentUser(req: Request) {
  const token = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
  if (!token) return null
  const { data, error } = await admin.auth.getUser(token)
  return error ? null : data.user
}

// Fields each route accepts. Anything else is refused, so a client cannot smuggle extra data into a handler.
const ROUTES: Record<string, { fields: string[]; perMinute: number }> = {
  initialize: { fields: ['order_id'], perMinute: 10 },
  verify: { fields: ['reference'], perMinute: 30 },
  refund: { fields: ['order_id', 'reason'], perMinute: 10 },
}

async function initialize(userId: string, body: Record<string, unknown>, frontend: string) {
  const orderId = Number(body.order_id)
  if (!Number.isInteger(orderId) || orderId < 1) return respond(400, 'order_id must be a positive integer')

  // The amount, email and reference come from OUR database, not from the client.
  const { data: start, error } = await admin.rpc('pay_start', { p_user: userId, p_order_id: orderId })
  if (error) return dbError(error)

  // Split payment: if the restaurant has a connected Paystack subaccount, the platform keeps a FLAT amount (its commission,
  // worked out by the database) and Paystack settles the rest straight to the restaurant. bearer:'subaccount' makes the
  // restaurant carry Paystack's fee. Everything here comes from our database, never from the request.
  const base = {
    email: start.email,
    amount: start.amount_kobo,
    currency: 'NGN',
    reference: start.reference,
    callback_url: Deno.env.get('PAYSTACK_CALLBACK_URL') ?? `${frontend}/payment/callback`,
    metadata: { order_id: start.order_id },
  }
  const attempt = async (split: boolean) =>
    await paystack('/transaction/initialize', {
      method: 'POST',
      body: JSON.stringify(split
        ? { ...base, subaccount: start.subaccount, transaction_charge: start.platform_kobo, bearer: 'subaccount' }
        : base),
    })

  let res: Response
  try {
    res = await attempt(Boolean(start.subaccount))
    if (!res.ok && start.subaccount) {
      // Paystack can refuse a split (for example the fee is bigger than the restaurant's share on a tiny order). Do not
      // block the customer: start an ordinary payment and clear the split terms so the books match what really happens.
      const refused = await res.clone().json().catch(() => null)
      console.error('paystack split refused, falling back to a normal payment', res.status, refused?.message)
      const { error: clearError } = await admin.rpc('pay_clear_split', { p_reference: start.reference })
      if (clearError) return dbError(clearError)
      res = await attempt(false)
    }
  } catch (e) {
    console.error('paystack initialize failed', e)
    return respond(502, 'Could not reach the payment provider. Please try again.')
  }
  const json = await res.json().catch(() => null)
  if (!res.ok || !json?.status) {
    console.error('paystack initialize rejected', res.status, json?.message)
    return respond(502, 'The payment provider rejected the request.')
  }
  return respond(200, 'Payment started', {
    authorization_url: json.data.authorization_url,
    reference: start.reference,
  })
}

async function verify(userId: string, body: Record<string, unknown>) {
  const reference = String(body.reference ?? '')
  if (!REF_RE.test(reference)) return respond(400, 'Invalid payment reference')

  // Only the owner of the order may verify its reference (others get a 404, so references can't be probed).
  const { data: info, error: lookupError } = await admin.rpc('pay_lookup', { p_reference: reference })
  if (lookupError) return dbError(lookupError)
  if (!info || info.user_id !== userId) return respond(404, 'Payment not found')

  let res: Response
  try {
    res = await paystack(`/transaction/verify/${encodeURIComponent(reference)}`)
  } catch (e) {
    console.error('paystack verify failed', e)
    return respond(502, 'Could not reach the payment provider. Please try again.')
  }
  const json = await res.json().catch(() => null)
  if (!res.ok || !json?.status || !json.data) {
    // Paystack answers 400 for a reference it has never seen (customer never reached the payment page).
    return respond(200, 'Payment not completed', { result: 'not_successful', order_id: info.order_id })
  }

  const { data, error } = await admin.rpc('pay_apply_charge', {
    p_reference: reference,
    p_amount_kobo: Number(json.data.amount),
    p_currency: String(json.data.currency ?? ''),
    p_success: json.data.status === 'success',
  })
  if (error) return dbError(error)
  if (data.result === 'amount_mismatch') {
    console.error('AMOUNT MISMATCH', reference, json.data.amount, json.data.currency)
    return respond(409, 'The amount paid does not match the order. Please contact the restaurant.', data)
  }
  return respond(200, 'Payment checked', data)
}

async function refund(userId: string, body: Record<string, unknown>) {
  const orderId = Number(body.order_id)
  const reason = String(body.reason ?? '')
  if (reason.length > 500) return respond(400, 'The reason is too long (500 characters at most)')
  if (!Number.isInteger(orderId) || orderId < 1) return respond(400, 'order_id must be a positive integer')

  // Step 1: reserve the refund row (also checks the caller is an active admin and the payment is refundable).
  const { data: reserved, error } = await admin.rpc('pay_reserve_refund', {
    p_admin: userId, p_order_id: orderId, p_reason: reason,
  })
  if (error) return dbError(error)

  // Step 2: ask Paystack. A clear rejection frees the row for a retry; a network error leaves it pending
  // (the outcome is unknown, and the refund webhook will settle it).
  let res: Response
  try {
    res = await paystack('/refund', {
      method: 'POST',
      body: JSON.stringify({
        transaction: reserved.transaction_reference,
        amount: reserved.amount_kobo,
        currency: 'NGN',
        customer_note: reason.trim().slice(0, 255),
        merchant_note: reason.trim().slice(0, 255),
      }),
    })
  } catch (e) {
    console.error('paystack refund: unknown outcome', e)
    return respond(502, 'The refund was sent but the result is unknown. Check the Paystack dashboard; it will update automatically.')
  }
  const json = await res.json().catch(() => null)
  if (!res.ok || !json?.status) {
    console.error('paystack refund rejected', res.status, json?.message)
    await admin.rpc('pay_apply_refund', { p_transaction_reference: reserved.transaction_reference, p_status: 'failed' })
    return respond(502, `Paystack rejected the refund: ${json?.message ?? 'unknown error'}`)
  }
  const s = String(json.data?.status ?? 'pending')
  const status = s === 'processed' ? 'processed' : s === 'failed' ? 'failed' : 'pending'
  const { data, error: applyError } = await admin.rpc('pay_apply_refund', {
    p_transaction_reference: reserved.transaction_reference,
    p_status: status,
    p_paystack_refund_id: json.data?.id != null ? String(json.data.id) : null,
  })
  if (applyError) return dbError(applyError)
  return respond(200, status === 'processed' ? 'Refund processed' : 'Refund started', data)
}

const handle = async (req: Request): Promise<Response> => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204 })
  if (req.method !== 'POST') return respond(405, 'Method not allowed')

  // A cheap per-address limit first, so floods of bad tokens cannot hammer the auth service.
  const ipOk = await allow(`pay:ip:${clientIp(req)}`, 120, 60)
  if (ipOk === null) return respond(503, 'Please try again in a moment')
  if (!ipOk) return respond(429, TOO_MANY)

  const user = await currentUser(req)
  if (!user) return respond(401, 'Authentication required')

  const route = new URL(req.url).pathname.replace(/\/+$/, '').split('/').pop() ?? ''
  const spec = ROUTES[route]
  if (!spec) return respond(404, 'Not found')
  const userOk = await allow(`pay:${route}:${user.id}`, spec.perMinute, 60)
  if (userOk === null) return respond(503, 'Please try again in a moment')
  if (!userOk) return respond(429, TOO_MANY)

  const body = await readJsonCapped(req)
  if (body === TOO_LARGE) return respond(413, 'Request too large')
  if (!body) return respond(400, 'Send a JSON body')
  const extra = Object.keys(body).find((k) => !spec.fields.includes(k))
  if (extra) return respond(400, `Unexpected field: ${extra.slice(0, 40)}`)

  try {
    if (route === 'initialize') return await initialize(user.id, body, pickOrigin(req))
    if (route === 'verify') return await verify(user.id, body)
    return await refund(user.id, body)
  } catch (e) {
    console.error('unhandled', e)
    return respond(500, 'Something went wrong. Please try again.')
  }
}

Deno.serve(async (req) => withCors(req, await handle(req)))
