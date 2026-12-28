// Sends the queued order emails. POST /notify (no input). Called by the database right after an order event
// (pg_net) and every minute by pg_cron if anything is still waiting.
// WHY it takes no input and needs no login: it only works through the outbox table. All a caller can do is make it
// send mail that was already due, so spamming the URL costs nothing but a database query. (No secret to leak.)
// Needs these Edge Function secrets: RESEND_API_KEY, MAIL_FROM (e.g. Restaurant <orders@yourdomain.com>).
// Optional: SITE_URL (links inside emails), RESTAURANT_NAME (the PLATFORM name, used for admin mail and old queued mail).
// Restaurant names are private: only the restaurant's own team mail ("new_order") carries the name. Customer and rider mail
// (received, status, rider assigned) comes from the platform and never names the restaurant; riders get the pickup address only.
import { createClient } from 'npm:@supabase/supabase-js@2'

const RESEND_API_KEY = Deno.env.get('RESEND_API_KEY')
const MAIL_FROM = Deno.env.get('MAIL_FROM')
const SITE = (Deno.env.get('SITE_URL') ?? 'https://restaurant-ordering-delivery.vercel.app').replace(/\/+$/, '')
const NAME = Deno.env.get('RESTAURANT_NAME') ?? 'Restaurant'   // the platform's own name

const secretKeys = Deno.env.get('SUPABASE_SECRET_KEYS')
const serviceKey = secretKeys ? JSON.parse(secretKeys)['default'] : Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const db = createClient(Deno.env.get('SUPABASE_URL')!, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } })

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

// Customer names and addresses are typed by users: escape everything before it goes into HTML.
const esc = (v: unknown) =>
  String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!))
const naira = (v: unknown) => '₦' + Number(v ?? 0).toLocaleString('en-NG', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
const payLabel = (m: string) => (m === 'online' ? 'Paid online' : m === 'cash_on_delivery' ? 'Cash on delivery' : String(m ?? ''))

// "Pizza Place <orders@domain.com>" from MAIL_FROM's address and a display name. Quotes, commas and control characters are
// removed so a restaurant name cannot break the header.
const MAIL_ADDRESS = (/<([^>]+)>/.exec(MAIL_FROM ?? '')?.[1] ?? MAIL_FROM ?? '').trim()
const fromFor = (display: string) => {
  const clean = display.replace(/[\u0000-\u001f"<>,;@\\]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 60)
  return clean ? `${clean} <${MAIL_ADDRESS}>` : MAIL_FROM!
}

type Item = { name: string; quantity: number; price: number }
type Row = { id: number; kind: string; to_email: string; to_name: string | null; payload: Record<string, any>; attempts: number }

function itemsText(items: Item[]) {
  return items.map((i) => `${i.quantity} x ${i.name}  ${naira(i.quantity * i.price)}`).join('\n')
}
function itemsHtml(items: Item[]) {
  return `<table style="width:100%;border-collapse:collapse">${items
    .map((i) => `<tr><td style="padding:4px 0">${esc(i.quantity)} × ${esc(i.name)}</td><td style="padding:4px 0;text-align:right">${naira(i.quantity * i.price)}</td></tr>`)
    .join('')}</table>`
}

// Each template returns { subject, intro, lines (plain facts), link, linkLabel, showItems }
function compose(row: Row) {
  const p = row.payload
  const id = p.order_id
  const hi = row.to_name ? `Hi ${row.to_name},` : 'Hi,'
  const total = naira(p.total)
  // Only the restaurant's own team may see its name. Customer and rider mail never carries it.
  const rn: string | null = row.kind === 'new_order' && p.restaurant_name ? String(p.restaurant_name) : null
  const at = rn ? ` from ${rn}` : ''
  const sub = rn ? `${rn}: ` : ''
  const rest = rn ? [`Restaurant: ${rn}`] : []
  switch (row.kind) {
    case 'order_received':
      return { subject: `${sub}we received your order #${id}`, intro: `${hi} thank you for your order${at}. We have received it and will confirm it shortly.`,
        facts: [...rest, `Order #${id}`, `Total: ${total} (${payLabel(p.payment_method)})`, `Delivering to: ${p.address}`], items: p.items,
        link: `${SITE}/orders/${id}`, linkLabel: 'Track your order' }
    case 'order_status': {
      const s = p.status
      const msg = s === 'confirmed' ? 'Your order has been confirmed.'
        : s === 'preparing' ? 'Your food is being prepared.' : 'Your order is on its way to you.'
      const subj = s === 'confirmed' ? `Order #${id} is confirmed` : s === 'preparing' ? `Order #${id} is being prepared` : `Order #${id} is on its way`
      return { subject: `${sub}${subj}`, intro: `${hi} ${msg}`, facts: [...rest, `Order #${id}`, `Total: ${total} (${payLabel(p.payment_method)})`], items: [],
        link: `${SITE}/orders/${id}`, linkLabel: 'Track your order' }
    }
    case 'new_order':
      return { subject: `${sub}new order #${id}: ${total} (${payLabel(p.payment_method)})`, intro: `${hi} a new order is waiting for you${at ? ' at ' + rn : ''}.`,
        facts: [...rest, `Order #${id}`, `Customer: ${p.customer_first_name ?? ''}`, `Total: ${total} (${payLabel(p.payment_method)})`,
          `Area: ${p.zone ?? 'Other area'}`, `Address: ${p.address}`], items: p.items,
        link: `${SITE}/restaurant/orders`, linkLabel: 'Open the orders page' }
    case 'rider_assigned':
      return { subject: `${sub}delivery assigned: order #${id}`, intro: `${hi} you have a new delivery${at}.`,
        facts: [...(p.restaurant_address ? [`Pick up at: ${p.restaurant_address}`] : []), `Order #${id}`, `Deliver to: ${p.address}`, `Area: ${p.zone ?? 'Other area'}`,
          `Customer: ${p.customer_first_name ?? ''}${p.customer_phone ? ' · ' + p.customer_phone : ''}`,
          p.payment_method === 'cash_on_delivery' ? `Collect cash: ${total}` : 'Already paid online: collect nothing'], items: [],
        link: `${SITE}/rider`, linkLabel: 'Open your deliveries' }
    case 'restaurant_pending':
      return { subject: `New restaurant application: ${p.restaurant_name}`, intro: `${hi} a restaurant has applied to join the platform and needs your review.`,
        facts: [`Restaurant: ${p.restaurant_name}`, `Applicant: ${p.applicant ?? ''}`, `Phone: ${p.phone ?? ''}`, `Address: ${p.address ?? ''}`], items: [],
        link: `${SITE}/admin/restaurants`, linkLabel: 'Review applications' }
    case 'restaurant_decision': {
      const d = p.decision
      const why = p.reason ? [`Reason: ${p.reason}`] : []
      const t = d === 'approve' ? { s: `${p.restaurant_name} is approved`, m: 'Good news: your restaurant is approved and now live. Log in to set up your menu, delivery areas and team.' }
        : d === 'reject' ? { s: `Your application for ${p.restaurant_name}`, m: 'We reviewed your application and could not approve it this time.' }
        : d === 'suspend' ? { s: `${p.restaurant_name} has been suspended`, m: 'Your restaurant is suspended and is not taking orders for now.' }
        : { s: `${p.restaurant_name} is live again`, m: 'Your restaurant has been reinstated and can take orders again.' }
      return { subject: t.s, intro: `${hi} ${t.m}`, facts: [`Restaurant: ${p.restaurant_name}`, ...why], items: [],
        link: `${SITE}/restaurant`, linkLabel: 'Open your dashboard' }
    }
    default:
      throw new Error(`unknown kind ${row.kind}`)
  }
}


function render(row: Row) {
  const c = compose(row)
  // Order mail comes "from" the restaurant it is about; platform mail (applications, decisions) from the platform.
  const brand = row.kind === 'new_order' && row.payload.restaurant_name ? String(row.payload.restaurant_name) : NAME
  const text = [c.intro, '', ...c.facts, ...(c.items.length ? ['', itemsText(c.items)] : []), '', `${c.linkLabel}: ${c.link}`, '', brand].join('\n')
  const html = `<div style="font-family:Arial,Helvetica,sans-serif;max-width:520px;margin:0 auto;color:#222;line-height:1.5">
<h2 style="margin:0 0 12px">${esc(brand)}</h2>
<p>${esc(c.intro)}</p>
<ul style="padding-left:18px">${c.facts.map((f) => `<li>${esc(f)}</li>`).join('')}</ul>
${c.items.length ? itemsHtml(c.items) : ''}
<p style="margin:20px 0"><a href="${esc(c.link)}" style="background:#c0392b;color:#fff;padding:10px 16px;border-radius:6px;text-decoration:none">${esc(c.linkLabel)}</a></p>
<p style="color:#888;font-size:12px">You get this email because of your account on ${esc(NAME)}${brand !== NAME ? `, for ${esc(brand)}` : ''}.</p></div>`
  return { subject: c.subject, text, html, from: fromFor(brand) }
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))

async function send(row: Row): Promise<{ ok: boolean; error?: string; permanent?: boolean }> {
  const { subject, text, html, from } = render(row)
  const res = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${RESEND_API_KEY}`,
      'Content-Type': 'application/json',
      // If we crash after Resend accepts the mail but before we record it, the retry carries the same key,
      // so Resend will not send a second copy.
      'Idempotency-Key': `outbox-${row.id}`,
    },
    body: JSON.stringify({ from, to: [row.to_email], subject, text, html }),
  })
  if (res.ok) return { ok: true }
  const body = (await res.text()).slice(0, 300)
  // 422 = Resend says the message itself is invalid (e.g. a bad address): retrying cannot help.
  return { ok: false, error: `Resend ${res.status}: ${body}`, permanent: res.status === 422 }
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ success: false, message: 'Use POST' }, 405)
  if (!RESEND_API_KEY || !MAIL_FROM) {
    // Nothing is claimed, so queued emails simply wait until the secrets are set.
    return json({ success: false, message: 'Email is not configured (set RESEND_API_KEY and MAIL_FROM)' }, 503)
  }

  const { data, error } = await db.rpc('claim_notifications', { p_limit: 20 })
  if (error) {
    console.error('claim failed', error)
    return json({ success: false, message: 'Could not read the queue' }, 500)
  }
  const rows = (data ?? []) as Row[]
  let sent = 0
  let failed = 0
  for (const row of rows) {
    let result: { ok: boolean; error?: string; permanent?: boolean }
    try {
      result = await send(row)
      // Resend allows about 2 requests a second on the free plan; a 429 just means "try again later".
    } catch (e) {
      result = { ok: false, error: `send threw: ${(e as Error).message}` }
    }
    const { error: fe } = await db.rpc('finish_notification', {
      p_id: row.id, p_ok: result.ok, p_error: result.error ?? null, p_permanent: result.permanent ?? false,
    })
    if (fe) console.error('finish failed', row.id, fe)
    if (result.ok) sent++
    else { failed++; console.error('email failed', row.id, row.kind, result.error) }
    await sleep(600)
  }
  return json({ success: true, message: 'Done', data: { claimed: rows.length, sent, failed } })
})
