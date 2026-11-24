/**
 * token-topup  — Cashfree payment gateway integration
 *
 * Called by the iOS app with:
 *   POST /functions/v1/token-topup
 *   Authorization: Bearer <user JWT>
 *   { action: "create", id: "<uuid>", amount: <int> }   → creates a Cashfree order
 *   { action: "status", id: "<uuid>" }                  → polls order status
 *
 * Environment variables required (set in Supabase Dashboard → Edge Functions → Secrets):
 *   CASHFREE_APP_ID         — Cashfree app ID
 *   CASHFREE_SECRET_KEY     — Cashfree secret key
 *   CASHFREE_ENV            — "sandbox" or "production"  (default: sandbox)
 *   SUPABASE_URL            — injected automatically
 *   SUPABASE_SERVICE_ROLE_KEY — injected automatically
 */

import { createClient } from 'npm:@supabase/supabase-js@2';

const GATEWAY = 'cashfree';
const headers = { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });

const admin = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
  { auth: { persistSession: false, autoRefreshToken: false } }
);

function cashfreeBase(): string {
  return Deno.env.get('CASHFREE_ENV') === 'production'
    ? 'https://api.cashfree.com'
    : 'https://sandbox.cashfree.com';
}

function cashfreeHeaders(): Record<string, string> {
  return {
    'x-client-id': Deno.env.get('CASHFREE_APP_ID')!,
    'x-client-secret': Deno.env.get('CASHFREE_SECRET_KEY')!,
    'x-api-version': '2023-08-01',
    'Content-Type': 'application/json',
  };
}

async function rpc(name: string, args: Record<string, unknown>) {
  const { data, error } = await admin.rpc(name, args);
  if (error) throw new Error(error.message);
  return data;
}

function isUUID(v: unknown): v is string {
  return typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
}

// ── action: create ────────────────────────────────────────────────────────────
async function handleCreate(userId: string, userEmail: string, id: string, amount: number) {
  // 1. Register the top-up in DB (idempotent — reuses row if already exists)
  const topup = await rpc('global_token_begin_paid_topup', {
    p_user: userId, p_id: id, p_amount: amount, p_gateway: GATEWAY,
  });

  // 2. If a checkout URL is already attached (previous partial run), return it
  if (topup.checkout_url) return topup;

  // 3. Create a Cashfree payment order
  //    order_id must be unique per Cashfree account; prefix with "rt-" to namespace
  const cfOrderId = `rt-${id}`;
  const orderResp = await fetch(`${cashfreeBase()}/pg/orders`, {
    method: 'POST',
    headers: cashfreeHeaders(),
    body: JSON.stringify({
      order_id: cfOrderId,
      order_amount: amount,          // ₹1 = 1 token, so amount tokens = ₹amount
      order_currency: 'INR',
      customer_details: {
        customer_id: userId,
        customer_email: userEmail,
        // phone is optional; Cashfree sandbox accepts without it
        customer_phone: '9999999999',
      },
      order_meta: {
        return_url: `raverse://payment-return?order_id=${id}&cf_order_id=${cfOrderId}`,
        notify_url: `${Deno.env.get('SUPABASE_URL')}/functions/v1/cashfree-webhook`,
      },
      order_note: `Raverse token top-up – ${amount} tokens`,
    }),
  });
  if (!orderResp.ok) {
    const err = await orderResp.text();
    throw new Error(`Cashfree order creation failed: ${err}`);
  }
  const order = await orderResp.json();
  const sessionId: string = order.payment_session_id;
  const checkoutUrl: string = order.payment_link ?? `${cashfreeBase()}/pg/view/payment/session/${sessionId}`;
  if (!sessionId || !checkoutUrl) throw new Error('Cashfree did not return a payment session.');

  // 4. Persist the checkout details in DB (idempotent)
  const attached = await rpc('global_token_attach_checkout', {
    p_id: id, p_session_id: sessionId, p_url: checkoutUrl,
  });
  return attached;
}

// ── action: status ────────────────────────────────────────────────────────────
async function handleStatus(userId: string, id: string) {
  // 1. Load the row from DB
  const { data: topup, error } = await admin
    .from('token_topups')
    .select('*')
    .eq('id', id)
    .single();
  if (error || !topup) throw new Error('Payment not found.');
  if (topup.user_id !== userId) throw new Error('This payment belongs to another account.');

  // 2. Already settled — return as-is (no extra gateway call)
  if (topup.status !== 'pending') return topup;
  if (!topup.gateway_session_id) return topup; // no checkout yet

  // 3. Query Cashfree for the order status
  const cfOrderId = `rt-${id}`;
  const statusResp = await fetch(`${cashfreeBase()}/pg/orders/${cfOrderId}`, {
    method: 'GET',
    headers: cashfreeHeaders(),
  });
  if (!statusResp.ok) {
    // Don't throw — just return the current DB state so the user can retry
    return topup;
  }
  const order = await statusResp.json();
  const orderStatus: string = order.order_status ?? '';

  if (orderStatus === 'PAID') {
    // Find the Cashfree payment ID from payments array if present
    const cfPaymentId: string = order.cf_order_id?.toString() ?? cfOrderId;
    const updated = await rpc('global_token_confirm_gateway_topup', {
      p_gateway: GATEWAY,
      p_session_id: topup.gateway_session_id,
      p_payment_id: cfPaymentId,
      p_amount_paise: BigInt(topup.amount) * 100n,
      p_currency: 'INR',
    });
    return updated;
  }

  if (orderStatus === 'EXPIRED' || orderStatus === 'CANCELLED') {
    const updated = await rpc('global_token_fail_gateway_topup', {
      p_gateway: GATEWAY,
      p_session_id: topup.gateway_session_id,
      p_status: orderStatus === 'EXPIRED' ? 'expired' : 'failed',
    });
    return updated;
  }

  // ACTIVE / unknown — still pending
  return topup;
}

// ── main handler ──────────────────────────────────────────────────────────────
Deno.serve(async (request) => {
  if (request.method !== 'POST') return json({ error: 'POST required.' }, 405);

  try {
    // Verify that env vars are configured
    if (!Deno.env.get('CASHFREE_APP_ID') || !Deno.env.get('CASHFREE_SECRET_KEY')) {
      return json({ error: 'Wallet payments are temporarily unavailable. Please try again later.' }, 503);
    }

    const auth = request.headers.get('Authorization') ?? '';
    if (!auth.startsWith('Bearer ')) return json({ error: 'Sign in to use tokens.' }, 401);

    const { data: { user }, error: authError } = await admin.auth.getUser(auth.slice(7));
    if (authError || !user || !user.email_confirmed_at || user.is_anonymous) {
      return json({ error: 'Verified sign-in required.' }, 401);
    }

    const bodyText = await request.text();
    if (bodyText.length > 4000) return json({ error: 'Request too large.' }, 413);
    const body = JSON.parse(bodyText);

    if (!isUUID(body.id)) return json({ error: 'Invalid request identifier.' }, 400);

    if (body.action === 'create') {
      if (!Number.isSafeInteger(body.amount) || body.amount < 1 || body.amount > 1_000_000) {
        return json({ error: 'Enter 1 to 1,000,000 whole tokens.' }, 400);
      }
      const result = await handleCreate(user.id, user.email!, body.id, body.amount);
      return json(result);
    }

    if (body.action === 'status') {
      const result = await handleStatus(user.id, body.id);
      return json(result);
    }

    return json({ error: 'Unknown action.' }, 400);
  } catch (err) {
    const msg = err instanceof Error ? err.message : 'Payment request failed.';
    // Surface 503 for Cashfree connectivity issues so the app can show a friendly message
    const status = msg.includes('unavailable') || msg.includes('failed:') ? 503 : 400;
    return json({ error: msg }, status);
  }
});
