// Google Maps Platform, server side. The Google SERVER key lives only here, as the Supabase secret GOOGLE_MAPS_SERVER_KEY.
// A browser never sees it, and a browser never supplies coordinates that get saved or ranked.
//
//   POST /geo/autocomplete          { input, session?, bias?: {lat,lng} }          public (rate limited) -> address suggestions
//   POST /geo/place                 { place_id, session? }                         public (rate limited) -> { label, lat, lng }
//   POST /geo/save-restaurant-pin   { restaurant_id, place_id, session? }          owner/manager or admin -> geocodes SERVER-side and saves
//   POST /geo/rank-riders           { order_id }                                   restaurant team or admin -> ranks online riders by
//                                                                                  real driving time (Google Routes), stores the queue
//
// COST CONTROL: every Google call is rate limited (per IP / per user per minute, plus a daily global cap) using public.geo_hit.
// FALLBACK: if Google is down or not configured, riders are still ranked, using a straight-line estimate (source = 'estimate').
import { createClient } from 'npm:@supabase/supabase-js@2'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
}
const secretKeys = Deno.env.get('SUPABASE_SECRET_KEYS')
const serviceKey = secretKeys ? JSON.parse(secretKeys)['default'] : Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const admin = createClient(Deno.env.get('SUPABASE_URL')!, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } })

const REGION = (Deno.env.get('GEO_REGION') ?? 'ng').toLowerCase()               // limit address suggestions to one country
const DAILY_AUTOCOMPLETE = Number(Deno.env.get('GEO_DAILY_AUTOCOMPLETE') ?? 5000)
const DAILY_PLACE = Number(Deno.env.get('GEO_DAILY_PLACE') ?? 2000)
const DAILY_ROUTES = Number(Deno.env.get('GEO_DAILY_ROUTES') ?? 3000)

function respond(status: number, message: string, data: unknown = null) {
  return new Response(JSON.stringify({ success: status < 400, message, data }), {
    status, headers: { ...cors, 'Content-Type': 'application/json' },
  })
}

class HttpError extends Error {
  constructor(public status: number, message: string) { super(message) }
}

// ---------- helpers ----------
// WHY cf-connecting-ip first: the platform's edge sets it, a caller cannot. The FIRST x-forwarded-for hop can be made up by
// the caller, so when we must fall back to it we take the LAST hop (the one the edge itself appended).
function clientIp(req: Request): string {
  const cf = req.headers.get('cf-connecting-ip')
  if (cf) return cf.trim().slice(0, 60)
  const hops = (req.headers.get('x-forwarded-for') ?? '').split(',').map((s) => s.trim()).filter(Boolean)
  return (hops[hops.length - 1] ?? 'unknown').slice(0, 60)
}

// Messages from our own database functions (raise exception ... errcode) are written for users; anything else is not.
const SAFE_CODES = new Set(['42501', 'P0002', '22023', '55000'])
function dbError(error: { code?: string; message: string }): HttpError {
  if (error.code && SAFE_CODES.has(error.code)) return new HttpError(error.code === '42501' ? 403 : 400, error.message)
  console.error('database error:', error.code, error.message)
  return new HttpError(400, 'Could not do that')
}

async function allow(key: string, limit: number, windowSeconds: number) {
  const { data, error } = await admin.rpc('geo_hit', { p_key: key, p_limit: limit, p_window_seconds: windowSeconds })
  if (error) throw new HttpError(503, 'Please try again in a moment')   // fail closed: no limiter, no paid call
  return data === true
}

async function userFrom(req: Request) {
  const token = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
  if (!token) return null
  const { data, error } = await admin.auth.getUser(token)
  if (error || !data.user) return null
  const { data: profile } = await admin.from('profiles').select('role, is_active').eq('id', data.user.id).maybeSingle()
  if (!profile || !profile.is_active) return null
  return { id: data.user.id, role: profile.role as string }
}

function serverKey(): string | null {
  return Deno.env.get('GOOGLE_MAPS_SERVER_KEY') || null
}

const SESSION_RE = /^[A-Za-z0-9_-]{8,64}$/
const PLACE_RE = /^[A-Za-z0-9_-]{10,300}$/
function cleanSession(v: unknown): string | undefined {
  return typeof v === 'string' && SESSION_RE.test(v) ? v : undefined
}
function num(v: unknown, min: number, max: number): number | null {
  return typeof v === 'number' && Number.isFinite(v) && v >= min && v <= max ? v : null
}
function posInt(v: unknown): number | null {
  return typeof v === 'number' && Number.isInteger(v) && v > 0 && v < 1e12 ? v : null
}

async function google(url: string, init: RequestInit & { fieldMask: string }) {
  const key = serverKey()
  if (!key) throw new HttpError(503, 'Address search is not configured yet')
  const { fieldMask, ...rest } = init
  let res: Response
  try {
    res = await fetch(url, {
      ...rest,
      signal: AbortSignal.timeout(8000),
      headers: { 'Content-Type': 'application/json', 'X-Goog-Api-Key': key, 'X-Goog-FieldMask': fieldMask },
    })
  } catch {
    throw new HttpError(502, 'The map service did not answer, please try again')
  }
  if (!res.ok) {
    // Log the status only; never the key, never the full request.
    console.error('google error', res.status, url.split('?')[0])
    throw new HttpError(502, 'The map service refused the request, please try again later')
  }
  return res.json()
}

async function placeDetails(placeId: string, session?: string) {
  const qs = session ? `?sessionToken=${encodeURIComponent(session)}` : ''
  const p = await google(`https://places.googleapis.com/v1/places/${encodeURIComponent(placeId)}${qs}`, {
    method: 'GET', fieldMask: 'id,formattedAddress,displayName,location',
  })
  const lat = p?.location?.latitude, lng = p?.location?.longitude
  if (typeof lat !== 'number' || typeof lng !== 'number') throw new HttpError(502, 'That place has no location')
  const label = String(p.formattedAddress ?? p.displayName?.text ?? '').slice(0, 255)
  return { label, lat, lng }
}

// ---------- actions ----------
async function autocomplete(req: Request, body: Record<string, unknown>) {
  const input = typeof body.input === 'string' ? body.input.trim() : ''
  if (input.length < 3 || input.length > 120) throw new HttpError(400, 'Type at least 3 characters')
  const user = await userFrom(req)
  const who = user ? `u:${user.id}` : `ip:${clientIp(req)}`
  if (!(await allow(`ac:${who}`, 30, 60))) throw new HttpError(429, 'Too many searches, slow down')
  // A daily cap per person too, so one client cannot use up the shared daily budget for everyone.
  if (!(await allow(`acd:${who}`, user ? 600 : 200, 86400))) throw new HttpError(429, 'Too many searches today, please try again tomorrow')
  if (!(await allow('g:autocomplete', DAILY_AUTOCOMPLETE, 86400))) throw new HttpError(429, 'Address search is busy, please try again later')

  const payload: Record<string, unknown> = { input, includedRegionCodes: [REGION], languageCode: 'en' }
  const session = cleanSession(body.session)
  if (session) payload.sessionToken = session
  const bias = body.bias as { lat?: unknown; lng?: unknown } | undefined
  const bl = bias ? num(bias.lat, -90, 90) : null, bn = bias ? num(bias.lng, -180, 180) : null
  if (bl !== null && bn !== null) payload.locationBias = { circle: { center: { latitude: bl, longitude: bn }, radius: 50000 } }

  const out = await google('https://places.googleapis.com/v1/places:autocomplete', {
    method: 'POST', body: JSON.stringify(payload),
    fieldMask: 'suggestions.placePrediction.placeId,suggestions.placePrediction.text.text,suggestions.placePrediction.structuredFormat',
  })
  const suggestions = (out?.suggestions ?? [])
    .map((s: any) => s.placePrediction)
    .filter((p: any) => p?.placeId)
    .slice(0, 6)
    .map((p: any) => ({
      place_id: String(p.placeId),
      text: String(p.text?.text ?? ''),
      main: String(p.structuredFormat?.mainText?.text ?? p.text?.text ?? ''),
      secondary: String(p.structuredFormat?.secondaryText?.text ?? ''),
    }))
  return respond(200, 'OK', { suggestions })
}

async function place(req: Request, body: Record<string, unknown>) {
  const placeId = typeof body.place_id === 'string' ? body.place_id : ''
  if (!PLACE_RE.test(placeId)) throw new HttpError(400, 'place_id is invalid')
  const user = await userFrom(req)
  const who = user ? `u:${user.id}` : `ip:${clientIp(req)}`
  if (!(await allow(`pl:${who}`, 20, 60))) throw new HttpError(429, 'Too many requests, slow down')
  if (!(await allow('g:place', DAILY_PLACE, 86400))) throw new HttpError(429, 'Address search is busy, please try again later')
  return respond(200, 'OK', await placeDetails(placeId, cleanSession(body.session)))
}

async function saveRestaurantPin(req: Request, body: Record<string, unknown>) {
  const user = await userFrom(req)
  if (!user) throw new HttpError(401, 'Authentication required')
  const restaurantId = posInt(body.restaurant_id)
  const placeId = typeof body.place_id === 'string' ? body.place_id : ''
  if (restaurantId === null || !PLACE_RE.test(placeId)) throw new HttpError(400, 'restaurant_id and place_id are required')
  if (!(await allow(`pin:u:${user.id}`, 10, 60))) throw new HttpError(429, 'Too many requests, slow down')
  if (!(await allow('g:place', DAILY_PLACE, 86400))) throw new HttpError(429, 'Address search is busy, please try again later')

  // Permission is checked in the database BEFORE we spend a Google call on it...
  const { data: ok } = await admin.rpc('geo_can_set_pin', { p_user: user.id, p_restaurant: restaurantId })
  if (ok !== true) throw new HttpError(403, "Only the restaurant's owner or manager can set its location")
  // A pin cannot be moved around all day: moving it is how someone could sweep the city for nearby riders.
  if (!(await allow(`pinr:${restaurantId}`, 5, 86400))) throw new HttpError(429, 'The location was changed too often today, try again tomorrow')
  // ...then Google tells US where the place is. The browser's idea of coordinates is never used.
  const p = await placeDetails(placeId, cleanSession(body.session))
  const { error } = await admin.rpc('geo_save_restaurant_location', {
    p_user: user.id, p_restaurant: restaurantId, p_lat: p.lat, p_lng: p.lng, p_label: p.label,
  })
  if (error) throw dbError(error)
  return respond(200, 'Location saved', { label: p.label, lat: p.lat, lng: p.lng })
}

// Straight-line fallback: 1.3 road factor at 25 km/h.
function estimate(straightKm: number) {
  return { eta_seconds: Math.round((straightKm * 1.3 / 25) * 3600), distance_m: Math.round(straightKm * 1300), source: 'estimate' as const }
}

async function rankRiders(req: Request, body: Record<string, unknown>) {
  const user = await userFrom(req)
  if (!user) throw new HttpError(401, 'Authentication required')
  const orderId = posInt(body.order_id)
  if (orderId === null) throw new HttpError(400, 'order_id is required')
  if (!(await allow(`rank:u:${user.id}`, 20, 60))) throw new HttpError(429, 'Too many requests, slow down')

  // 1. Who could take it, and where they are (the database checks that THIS user works for THIS order's restaurant).
  const { data: cand, error: candErr } = await admin.rpc('dispatch_candidates', { p_user: user.id, p_order: orderId })
  if (candErr) {
    const e = dbError(candErr)
    throw new HttpError(candErr.code === 'P0002' ? 404 : candErr.code === '55000' ? 409 : e.status, e.message)
  }
  const riders = (cand.riders ?? []) as { rider_id: string; lat: number; lng: number; straight_km: number }[]
  const rest = cand.restaurant as { lat: number; lng: number }

  // 2. Real driving time rider -> restaurant from Google Routes (one request for all riders). Any failure = estimate.
  const results = new Map<string, { eta_seconds: number; distance_m: number; source: 'google' | 'estimate' }>()
  let googleUsed = false
  if (riders.length > 0 && serverKey() && (await allow('g:routes', DAILY_ROUTES, 86400))) {
    try {
      const out = await google('https://routes.googleapis.com/distanceMatrix/v2:computeRouteMatrix', {
        method: 'POST',
        fieldMask: 'originIndex,destinationIndex,duration,distanceMeters,condition',
        body: JSON.stringify({
          origins: riders.map((r) => ({ waypoint: { location: { latLng: { latitude: r.lat, longitude: r.lng } } } })),
          destinations: [{ waypoint: { location: { latLng: { latitude: rest.lat, longitude: rest.lng } } } }],
          travelMode: 'DRIVE',
          routingPreference: 'TRAFFIC_AWARE',
        }),
      })
      for (const el of Array.isArray(out) ? out : []) {
        const r = riders[el.originIndex]
        const secs = typeof el.duration === 'string' ? parseInt(el.duration, 10) : NaN
        if (r && el.condition === 'ROUTE_EXISTS' && Number.isFinite(secs) && typeof el.distanceMeters === 'number') {
          results.set(r.rider_id, { eta_seconds: secs, distance_m: el.distanceMeters, source: 'google' })
          googleUsed = true
        }
      }
    } catch (e) {
      console.error('routes failed, using estimates:', e instanceof Error ? e.message : e)
    }
  }
  const rankings = riders.map((r) => ({ rider_id: r.rider_id, ...(results.get(r.rider_id) ?? estimate(r.straight_km)) }))

  // 3. Store the queue (closest first). The cascade uses exactly this order.
  const { error: setErr } = await admin.rpc('dispatch_set_ranking', { p_user: user.id, p_order: orderId, p_rankings: rankings })
  if (setErr) {
    const e = dbError(setErr)
    throw new HttpError(setErr.code === 'P0002' ? 404 : setErr.code === '55000' ? 409 : e.status, e.message)
  }

  // 4. Return what the screen needs: first name, minutes, km. No contact details.
  const { data: queue } = await admin
    .from('delivery_offers')
    .select('rider_id, rank, eta_seconds, distance_m, source, profiles!delivery_offers_rider_id_fkey(first_name)')
    .eq('order_id', orderId).eq('status', 'queued').order('rank')
  const list = (queue ?? []).map((q: any) => ({
    rider_id: q.rider_id, rank: q.rank, first_name: q.profiles?.first_name ?? 'Rider',
    eta_minutes: Math.max(1, Math.ceil(q.eta_seconds / 60)), distance_km: Math.round(q.distance_m / 100) / 10, source: q.source,
  }))
  return respond(200, list.length ? 'OK' : 'No riders are available right now', { riders: list, google: googleUsed })
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  if (req.method !== 'POST') return respond(405, 'Method not allowed')
  try {
    const body = (await req.json().catch(() => null)) as Record<string, unknown> | null
    if (!body || typeof body !== 'object') return respond(400, 'Send a JSON body')
    const action = new URL(req.url).pathname.replace(/\/+$/, '').split('/').pop()
    switch (action) {
      case 'autocomplete': return await autocomplete(req, body)
      case 'place': return await place(req, body)
      case 'save-restaurant-pin': return await saveRestaurantPin(req, body)
      case 'rank-riders': return await rankRiders(req, body)
      default: return respond(404, 'Unknown action')
    }
  } catch (e) {
    if (e instanceof HttpError) return respond(e.status, e.message)
    console.error('geo failed:', e instanceof Error ? e.message : e)
    return respond(500, 'Something went wrong')
  }
})
