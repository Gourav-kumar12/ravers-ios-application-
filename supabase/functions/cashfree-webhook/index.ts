/**
 * cashfree-webhook  — receives Cashfree payment event notifications
 *
 * Cashfree posts to this URL after every payment state change.
 * Credits token top-ups ("rt-<uuid>") and marks product orders paid ("ro-<uuid>").
 *
 * Signature verification (Cashfree v2):
 *   HMAC-SHA256( timestamp + rawBody, CASHFREE_SECRET_KEY )  → base64
 *   Header: x-webhook-signature (base64), x-webhook-timestamp (epoch seconds)
 *
 * Environment variables required:
 *   CASHFREE_SECRET_KEY     — same key used in token-topup
 *   SUPABASE_URL            — injected automatically
 *   SUPABASE_SERVICE_ROLE_KEY — injected automatically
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

async function verifySignature(rawBody: string, signature: string, timestamp: string): Promise<boolean> {
  const secret = Deno.env.get('CASHFREE_SECRET_KEY');
  if (!secret) return false;
  const message = timestamp + rawBody;
  const key = await crypto.subtle.importKey(
    'raw', new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']
  );
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(message));
  const computed = btoa(String.fromCharCode(...new Uint8Array(sig)));
  // Timing-safe comparison
  if (computed.length !== signature.length) return false;
  let diff = 0;
  for (let i = 0; i < computed.length; i++) diff |= computed.charCodeAt(i) ^ signature.charCodeAt(i);
  return diff === 0;
}

async function rpc(name: string, args: Record<string, unknown>) {
  const { data, error } = await admin.rpc(name, args);
  if (error) throw new Error(error.message);
  return data;
}

Deno.serve(async (request) => {
  if (request.method !== 'POST') return json({ error: 'POST required.' }, 405);

  const rawBody = await request.text();
  const signature = request.headers.get('x-webhook-signature') ?? '';
  const timestamp = request.headers.get('x-webhook-timestamp') ?? '';

  // Reject events with a stale timestamp (> 5 minutes)
  const tsSeconds = parseInt(timestamp, 10);
  if (isNaN(tsSeconds) || Math.abs(Date.now() / 1000 - tsSeconds) > 300) {
    return json({ error: 'Webhook timestamp invalid or expired.' }, 401);
  }

  if (!await verifySignature(rawBody, signature, timestamp)) {
    return json({ error: 'Webhook signature verification failed.' }, 401);
  }

  let event: Record<string, unknown>;
  try {
    event = JSON.parse(rawBody);
  } catch {
    return json({ error: 'Invalid JSON.' }, 400);
  }

  const type = (event.type as string) ?? '';
  const data = (event.data as Record<string, unknown>) ?? {};
  const order = (data.order as Record<string, unknown>) ?? {};
  const payment = (data.payment as Record<string, unknown>) ?? {};

  const cfOrderId = (order.order_id as string) ?? '';

  // Product orders: "ro-<uuid>"
  if (cfOrderId.startsWith('ro-')) {
    if (type === 'PAYMENT_SUCCESS_WEBHOOK') {
      const cfPaymentId = (payment.cf_payment_id as number | string)?.toString() ?? cfOrderId;
      const amountPaise = Math.round(parseFloat((order.order_amount as string | number)?.toString() ?? '0') * 100);
      const group = String(payment.payment_group ?? '').toLowerCase();
      const method = group.includes('upi') ? 'upi'
        : group.includes('card') ? 'card'
        : group.includes('net_banking') ? 'netbanking'
        : (group.includes('wallet') || group.includes('app')) ? 'wallet' : 'online';
      try {
        await rpc('order_confirm_gateway_payment', {
          p_gateway_order_id: cfOrderId, p_payment_id: cfPaymentId, p_amount_paise: amountPaise, p_method: method,
        });
      } catch (err) {
        // Money was captured but the order is not marked paid. Answer non-2xx so Cashfree
        // retries (a transient DB error heals itself); persistent failures stay in the logs
        // under this tag for manual reconciliation.
        console.error('PAID_ORDER_NOT_CONFIRMED', cfOrderId, cfPaymentId, amountPaise, err);
        return json({ error: 'Order confirmation failed.' }, 500);
      }
    }
    // Failed / dropped attempts leave the order pending so the customer can retry.
    return json({ received: true });
  }

  // Token top-ups: "rt-<uuid>"
  if (!cfOrderId.startsWith('rt-')) {
    // Not one of our orders — ignore silently
    return json({ received: true });
  }
  const topupId = cfOrderId.slice(3); // strip "rt-" prefix
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(topupId)) {
    return json({ received: true });
  }

  // Retrieve the DB row to get the gateway_session_id and amount
  const { data: topup, error: fetchErr } = await admin
    .from('token_topups')
    .select('gateway_session_id, amount, status')
    .eq('id', topupId)
    .single();

  if (fetchErr || !topup) return json({ received: true }); // unknown order — ignore
  if (topup.status !== 'pending') return json({ received: true }); // already settled
  if (!topup.gateway_session_id) return json({ received: true });

  if (type === 'PAYMENT_SUCCESS_WEBHOOK') {
    const cfPaymentId = (payment.cf_payment_id as number | string)?.toString() ?? cfOrderId;
    const orderAmount = parseFloat((order.order_amount as string | number)?.toString() ?? '0');
    const amountPaise = Math.round(orderAmount * 100);

    if (amountPaise !== topup.amount * 100) {
      // Amount mismatch — do NOT credit; flag for manual review via audit log
      await admin.from('token_admin_audit').insert({
        actor_id: null,
        action: 'gateway_amount_mismatch',
        subject_id: topupId,
        details: { expected: topup.amount, received_paise: amountPaise, cf_payment_id: cfPaymentId },
      });
      return json({ received: true }, 200);
    }

    try {
      await rpc('global_token_confirm_gateway_topup', {
        p_gateway: GATEWAY,
        p_session_id: topup.gateway_session_id,
        p_payment_id: cfPaymentId,
        p_amount_paise: amountPaise,
        p_currency: 'INR',
      });
    } catch (err) {
      // Log but return 200 so Cashfree doesn't retry indefinitely
      console.error('confirm_gateway_topup error:', err);
    }
    return json({ received: true });
  }

  if (type === 'PAYMENT_FAILED_WEBHOOK' || type === 'PAYMENT_USER_DROPPED_WEBHOOK') {
    try {
      await rpc('global_token_fail_gateway_topup', {
        p_gateway: GATEWAY,
        p_session_id: topup.gateway_session_id,
        p_status: 'failed',
      });
    } catch (err) {
      console.error('fail_gateway_topup error:', err);
    }
    return json({ received: true });
  }

  // Any other event type (e.g. REFUND) — acknowledge without action
  return json({ received: true });
});
