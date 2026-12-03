// Admin-only: invite a new STAFF or RIDER by email. POST /invite-user { email, first_name, last_name, role }
// Also: POST /invite-user { action: 'resend', user_id } re-sends the invite to someone who has NOT accepted yet.
// WHY an Edge Function: creating a login account needs the service key, which must never reach a browser.
// Flow: verify the caller is an active admin -> Supabase emails the invite link -> the sign-up trigger makes a
// customer profile -> we set the role -> the person opens the link and chooses their own password
// (the admin never sees or sets a password).
import { createClient } from 'npm:@supabase/supabase-js@2'

// ALLOWED_ORIGIN may list several site addresses, comma-separated (e.g. the live site and http://localhost:5173).
// The first one is the default. Links we create (payment return page, invite page) point back to the site that
// made the request, but only if it is in the list. Browser access (CORS) uses the same list, see withCors below.
const ORIGINS = (Deno.env.get('ALLOWED_ORIGIN') ?? 'http://localhost:5173').split(',').map((s) => s.trim().replace(/\/+$/, '')).filter(Boolean)
const ORIGIN = ORIGINS[0]
const pickOrigin = (req: Request) => {
  const o = req.headers.get('Origin')
  return o && ORIGINS.includes(o) ? o : ORIGIN
}
const EMAIL_RE = /^[^\s@]{1,64}@[^\s@]{1,255}\.[^\s@]{2,}$/
const ROLES = ['staff', 'rider'] // admins are promoted deliberately from the Users tab, not by invite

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

const handle = async (req: Request): Promise<Response> => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204 })
  if (req.method !== 'POST') return respond(405, 'Method not allowed')

  try {
    const ipOk = await allow(`invite:ip:${clientIp(req)}`, 60, 60)
    if (ipOk === null) return respond(503, 'Please try again in a moment')
    if (!ipOk) return respond(429, TOO_MANY)
    // 1. Who is calling? Must be a signed-in, ACTIVE admin (checked in the database, not from the token).
    const token = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
    if (!token) return respond(401, 'Authentication required')
    const { data: caller, error: callerError } = await admin.auth.getUser(token)
    if (callerError || !caller.user) return respond(401, 'Authentication required')
    const { data: profile } = await admin.from('profiles').select('role, is_active').eq('id', caller.user.id).maybeSingle()
    if (!profile || profile.role !== 'admin' || !profile.is_active) return respond(403, 'Only an admin can invite people')

    const adminOk = await allow(`invite:u:${caller.user.id}`, 10, 60)
    if (adminOk === null) return respond(503, 'Please try again in a moment')
    if (!adminOk) return respond(429, TOO_MANY)

    // 2. Validate input. Only the named fields below are ever read; anything else in the body is ignored.
    const body = await readJsonCapped(req)
    if (body === TOO_LARGE) return respond(413, 'Request too large')
    if (!body) return respond(400, 'Send a JSON body')

    // 2b. Resend: only for an existing person who was invited and has never signed in. This keeps the button from
    //     being used to email arbitrary accounts. Their role is left exactly as it is.
    if (body.action === 'resend') {
      const userId = String(body.user_id ?? '')
      if (!/^[0-9a-f-]{36}$/i.test(userId)) return respond(400, 'user_id is required')
      const { data: found, error: findError } = await admin.auth.admin.getUserById(userId)
      const target = found?.user
      if (findError || !target) return respond(404, 'User not found')
      if (!target.invited_at || target.last_sign_in_at) {
        return respond(409, 'This person has already accepted their invitation, so there is nothing to resend.')
      }
      if (!target.email) return respond(400, 'This user has no email address')
      const { error: resendError } = await admin.auth.admin.inviteUserByEmail(target.email, {
        data: target.user_metadata ?? {},
        redirectTo: `${pickOrigin(req)}/set-password`,
      })
      if (resendError) {
        const msg = (resendError.message ?? '').toLowerCase()
        if (resendError.status === 429 || msg.includes('rate limit')) {
          return respond(429, 'Too many emails sent recently. Please wait a few minutes and try again.')
        }
        console.error('resend failed', resendError.status, resendError.message)
        return respond(502, 'Could not re-send the invitation email. Please try again.')
      }
      return respond(200, `Invitation re-sent to ${target.email}`, { user_id: userId })
    }

    const email = String(body.email ?? '').trim().toLowerCase()
    const first = String(body.first_name ?? '').trim()
    const last = String(body.last_name ?? '').trim()
    const role = String(body.role ?? '')
    if (!EMAIL_RE.test(email) || email.length > 254) return respond(400, 'Enter a valid email address')
    if (!first || first.length > 100 || !last || last.length > 100) return respond(400, 'First and last name are required (max 100 characters each)')
    if (!ROLES.includes(role)) return respond(400, 'Role must be staff or rider')

    // 3. Send the invite (Supabase emails the link; the new user is created unconfirmed).
    const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
      data: { first_name: first, last_name: last },
      redirectTo: `${pickOrigin(req)}/set-password`,
    })
    if (inviteError || !invited?.user) {
      const msg = (inviteError?.message ?? '').toLowerCase()
      if (msg.includes('already') || msg.includes('registered') || inviteError?.status === 422) {
        return respond(409, 'An account with this email already exists. Find them under Users and change their role instead.')
      }
      if (inviteError?.status === 429 || msg.includes('rate limit')) {
        return respond(429, 'Too many emails sent recently. Please wait a few minutes and try again.')
      }
      console.error('invite failed', inviteError?.status, inviteError?.message)
      return respond(502, 'Could not send the invitation email. Please try again.')
    }

    // 4. The sign-up trigger created a customer profile; give it the invited role.
    const { data: updated, error: roleError } = await admin
      .from('profiles').update({ role }).eq('id', invited.user.id).select('id')
    if (roleError || !updated?.length) {
      console.error('role update failed', roleError?.message)
      return respond(500, 'The invitation was sent but the role could not be set. Open Users and set it there.')
    }
    return respond(200, `Invitation sent to ${email}`, { user_id: invited.user.id, role })
  } catch (e) {
    console.error('unhandled', e)
    return respond(500, 'Something went wrong. Please try again.')
  }
}

Deno.serve(async (req) => withCors(req, await handle(req)))
