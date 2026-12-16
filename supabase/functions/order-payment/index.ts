/**
 * order-payment — Cashfree online payment for product orders
 *
 *   POST /functions/v1/order-payment
 *   Authorization: Bearer <user JWT>
 *   { action: "create", id: "<uuid>", items: [...], address: {...}, from_vault: bool }
 *       → saves the order as pending, creates Cashfree order "ro-<uuid>",
 *         returns { order, payment_session_id, cf_order_id }
 *   { action: "status", id: "<uuid>" }
 *       → asks Cashfree for the order status, marks the order paid if PAID,
 *         returns { order, payment_session_id, cf_order_id }
 *
 * The order total is computed in the database; the app never sends an amount.
 * Secrets: CASHFREE_APP_ID, CASHFREE_SECRET_KEY, CASHFREE_ENV (sandbox|production).
 */

import { createClient } from 'npm:@supabase/supabase-js@2';

const GATEWAY = 'cashfree';
const headers = {
  'Content-Type': 'application/json',
  'Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'no-referrer',
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });

const admin = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
  { auth: { persistSession: false, autoRefreshToken: false } }
);

const cashfreeBase = () =>
  Deno.env.get('CASHFREE_ENV') === 'production' ? 'https://api.cashfree.com' : 'https://sandbox.cashfree.com';

const cashfreeHeaders = () => ({
  'x-client-id': Deno.env.get('CASHFREE_APP_ID')!,
  'x-client-secret': Deno.env.get('CASHFREE_SECRET_KEY')!,
  'x-api-version': '2023-08-01',
  'Content-Type': 'application/json',
});

class GatewayError extends Error {}

async function rpc(name: string, args: Record<string, unknown>) {
  const { data, error } = await admin.rpc(name, args);
  if (error) {
    // P0001 = our own `raise exception '...'` messages, written for customers.
    // Anything else (constraint names, SQL details) is logged, never returned.
    if (error.code === 'P0001') throw new Error(error.message);
    console.error(`${name} failed:`, error.code, error.message);
    throw new GatewayError('Database error');
  }
  return data;
}

const isUUID = (v: unknown): v is string =>
  typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);

/** Cashfree's payment_group → our orders.payment_method values. */
function methodFrom(group: unknown): string {
  const g = String(group ?? '').toLowerCase();
  if (g.includes('upi')) return 'upi';
  if (g.includes('card')) return 'card';
  if (g.includes('net_banking') || g.includes('netbanking')) return 'netbanking';
  if (g.includes('wallet') || g.includes('app')) return 'wallet';
  return 'online';
}

const reply = (order: Record<string, unknown>) => ({
  order,
  payment_session_id: order.gateway_session_id ?? null,
  cf_order_id: order.gateway_order_id ?? null,
});

async function handleCreate(user: { id: string; email?: string }, body: Record<string, unknown>) {
  const order = await rpc('order_begin_gateway_payment', {
    p_user: user.id,
    p_id: body.id,
    p_items: body.items,
    p_address: body.address,
    p_from_vault: body.from_vault === true,
    p_gateway: GATEWAY,
  });
  if (order.user_id !== user.id) throw new Error('This order belongs to another account.');
  if (order.payment_status === 'paid') return reply(order);
  if (order.gateway !== GATEWAY || !order.gateway_order_id) {
    throw new Error('This order was already placed with another payment method.');
  }
  if (order.gateway_session_id) return reply(order); // retry → reuse the session

  const cfOrderId: string = order.gateway_order_id;
  const address = (order.shipping_address ?? {}) as Record<string, string>;
  const digits = String(address.phone ?? '').replace(/\D/g, '').slice(-10);

  const resp = await fetch(`${cashfreeBase()}/pg/orders`, {
    method: 'POST',
    headers: cashfreeHeaders(),
    body: JSON.stringify({
      order_id: cfOrderId,
      order_amount: order.total,
      order_currency: 'INR',
      customer_details: {
        customer_id: user.id,
        customer_email: user.email,
        customer_name: String(address.name ?? '').slice(0, 100) || undefined,
        customer_phone: digits.length === 10 ? digits : '9999999999',
      },
      order_meta: {
        return_url: `raverse://payment-return?order_id=${order.id}&cf_order_id=${cfOrderId}`,
        notify_url: `${Deno.env.get('SUPABASE_URL')}/functions/v1/cashfree-webhook`,
      },
      order_note: `Raverse order ${order.id}`,
    }),
  });

  let cf: Record<string, unknown>;
  if (resp.ok) {
    cf = await resp.json();
  } else {
    // Order may already exist at Cashfree (earlier attempt lost its response).
    const existing = await fetch(`${cashfreeBase()}/pg/orders/${cfOrderId}`, { headers: cashfreeHeaders() });
    if (!existing.ok) throw new GatewayError(`Cashfree order creation failed: ${await resp.text()}`);
    cf = await existing.json();
  }
  const sessionId = cf.payment_session_id as string | undefined;
  if (!sessionId) throw new GatewayError('Cashfree did not return a payment session.');

  return reply(await rpc('order_attach_gateway_session', { p_id: order.id, p_session_id: sessionId }));
}

async function handleStatus(userId: string, id: string) {
  const { data: order, error } = await admin.from('orders').select('*').eq('id', id).single();
  if (error || !order) throw new Error('Order not found.');
  if (order.user_id !== userId) throw new Error('This order belongs to another account.');
  if (order.payment_status === 'paid' || !order.gateway_order_id) return reply(order);

  const cfOrderId: string = order.gateway_order_id;
  const statusResp = await fetch(`${cashfreeBase()}/pg/orders/${cfOrderId}`, { headers: cashfreeHeaders() });
  if (!statusResp.ok) return reply(order);
  const cf = await statusResp.json();
  const status = String(cf.order_status ?? '');

  if (status === 'PAID') {
    // Find the successful payment for its real id + method.
    let paymentId = '';
    let method = 'online';
    const paymentsResp = await fetch(`${cashfreeBase()}/pg/orders/${cfOrderId}/payments`, { headers: cashfreeHeaders() });
    if (paymentsResp.ok) {
      const payments = (await paymentsResp.json()) as Record<string, unknown>[];
      const ok = Array.isArray(payments) ? payments.find((p) => p.payment_status === 'SUCCESS') : undefined;
      if (ok) { paymentId = String(ok.cf_payment_id ?? ''); method = methodFrom(ok.payment_group); }
    }
    const paise = Math.round(parseFloat(String(cf.order_amount ?? '0')) * 100);
    return reply(await rpc('order_confirm_gateway_payment', {
      p_gateway_order_id: cfOrderId, p_payment_id: paymentId || cfOrderId, p_amount_paise: paise, p_method: method,
    }));
  }
  if (status === 'EXPIRED' || status === 'TERMINATED') {
    return reply(await rpc('order_fail_gateway_payment', { p_gateway_order_id: cfOrderId }));
  }
  return reply(order);
}

Deno.serve(async (request) => {
  if (request.method !== 'POST') return json({ error: 'POST required.' }, 405);
  try {
    if (!Deno.env.get('CASHFREE_APP_ID') || !Deno.env.get('CASHFREE_SECRET_KEY')) {
      return json({ error: 'Online payments are temporarily unavailable. Please try again later.' }, 503);
    }
    const auth = request.headers.get('Authorization') ?? '';
    if (!auth.startsWith('Bearer ')) return json({ error: 'Sign in to pay.' }, 401);
    const { data: { user }, error: authError } = await admin.auth.getUser(auth.slice(7));
    if (authError || !user || user.is_anonymous) return json({ error: 'Sign in again to pay.' }, 401);

    const text = await request.text();
    if (text.length > 200_000) return json({ error: 'Request too large.' }, 413);
    let body: Record<string, unknown>;
    try {
      body = JSON.parse(text);
    } catch {
      return json({ error: 'Invalid request.' }, 400);
    }
    if (!body || typeof body !== 'object' || !isUUID(body.id)) return json({ error: 'Invalid order identifier.' }, 400);

    if (body.action === 'create') return json(await handleCreate(user, body));
    if (body.action === 'status') return json(await handleStatus(user.id, body.id));
    return json({ error: 'Unknown action.' }, 400);
  } catch (err) {
    const msg = err instanceof Error ? err.message : 'Payment request failed.';
    if (err instanceof GatewayError) {
      console.error(msg);
      return json({ error: 'Payment could not be started. Please try again.' }, 503);
    }
    return json({ error: msg }, 400);
  }
});
