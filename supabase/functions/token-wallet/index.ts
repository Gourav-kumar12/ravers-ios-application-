import { createClient } from 'npm:@supabase/supabase-js@2';
import { base64, decode, importPrivate, importPublic, signDocument, verifyPacket, UUID } from '../_shared/token-crypto.mjs';

const url = Deno.env.get('SUPABASE_URL')!;
const project = new URL(url).host;
const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false, autoRefreshToken: false } });
const headers = { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });
const id = (value: unknown) => {
  if (typeof value !== 'string' || !UUID.test(value)) throw Error('Invalid request identifier.');
  return value;
};
async function rpc(name: string, args: Record<string, unknown>) {
  const { data, error } = await admin.rpc(name, args);
  if (error) throw Error(error.message);
  return data;
}
let signingKey: CryptoKey;
let publicKey: string;
let keyLoading: Promise<void> | undefined;
async function keys() {
  if (!keyLoading) keyLoading = loadKeys().catch(error => { keyLoading = undefined; throw error; });
  await keyLoading;
}
async function loadKeys() {
    let privateValue = Deno.env.get('TOKEN_ISSUER_PRIVATE_KEY');
    let publicValue = Deno.env.get('TOKEN_ISSUER_PUBLIC_KEY');
    if (Boolean(privateValue) !== Boolean(publicValue)) throw Error('Configure both token signing keys.');
    if (!privateValue) {
      let { data: row, error } = await admin.from('token_issuer_keys').select('private_key,public_key').eq('key_id', 'primary').maybeSingle();
      if (error) throw Error('Token signing storage is unavailable. Apply the token migration first.');
      if (!row) {
        const generated = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign','verify']);
        const candidate = { key_id: 'primary', private_key: base64(await crypto.subtle.exportKey('pkcs8', generated.privateKey)),
          public_key: base64(await crypto.subtle.exportKey('spki', generated.publicKey)) };
        const saved = await admin.from('token_issuer_keys').upsert(candidate, { onConflict: 'key_id', ignoreDuplicates: true });
        if (saved.error) throw Error('Could not initialize token signing.');
        const reread = await admin.from('token_issuer_keys').select('private_key,public_key').eq('key_id', 'primary').single();
        if (reread.error) throw Error('Could not read the token issuer.');
        row = reread.data;
      }
      privateValue = row!.private_key; publicValue = row!.public_key;
    }
    const candidateKey = await importPrivate(privateValue);
    await importPublic(publicValue);
    const probe = await signDocument({ kind: 'key-check' }, candidateKey);
    const { verifyText } = await import('../_shared/token-crypto.mjs');
    if (!await verifyText(probe.payload, probe.signature, await importPublic(publicValue))) throw Error('Token signing keys do not match.');
    signingKey = candidateKey;
    publicKey = publicValue!;
}
const epoch = (value: string) => Math.floor(new Date(value).getTime() / 1000);
async function allowance(row: Record<string, any>) {
  return { document: await signDocument({
    version: 1, kind: 'allowance', project,
    id: row.id, user_id: row.user_id, device_id: row.device_id,
    wallet_id: row.wallet_id, event_id: row.event_id, amount: row.amount,
    expires_at: epoch(row.expires_at), redeem_until: epoch(row.redeem_until),
    received_expires_at: epoch(row.received_expires_at),
  }, signingKey), spent: row.spent };
}

Deno.serve(async request => {
  if (request.method !== 'POST') return json({ error: 'POST required.' }, 405);
  try {
    const auth = request.headers.get('Authorization') ?? '';
    if (!auth.startsWith('Bearer ')) return json({ error: 'Sign in to use tokens.' }, 401);
    const { data: { user }, error } = await admin.auth.getUser(auth.slice(7));
    if (error || !user || !user.email_confirmed_at || user.is_anonymous) return json({ error: 'Verified sign-in required.' }, 401);
    const bodyText = await request.text();
    if (bodyText.length > 64000) return json({ error: 'Wallet request is too large.' }, 413);
    const body = JSON.parse(bodyText);
    await keys();
    if (body.action === 'bootstrap') {
      const device = id(body.device_id);
      await importPublic(body.public_key);
      const identity = await rpc('token_register_device', { p_user: user.id, p_device: device, p_public_key: body.public_key });
      const snapshot = await rpc('token_snapshot', { p_user: user.id, p_device: device });
      snapshot.allowances = await Promise.all(snapshot.allowances.map(allowance));
      return json({
        issuer_key: publicKey,
        identity: await signDocument({ version: 1, kind: 'identity', project, ...identity,
          expires_at: Math.floor(Date.now() / 1000) + 30 * 86400 }, signingKey),
        snapshot,
      });
    }
    if (body.action === 'reserve') {
      if (!Number.isSafeInteger(body.amount) || body.amount < 1 || body.amount > 1000000) throw Error('Enter a valid whole-token amount.');
      const row = await rpc('token_reserve', { p_user: user.id, p_device: id(body.device_id),
        p_wallet: id(body.wallet_id), p_amount: body.amount, p_id: id(body.request_id) });
      return json(await allowance(row));
    }
    if (body.action === 'settle') {
      const transfer = await verifyPacket(body.packet, await importPublic(publicKey), project);
      if (transfer.sender_id !== user.id && transfer.recipient_id !== user.id) return json({ error: 'This transfer belongs to another account.' }, 403);
      const saved = await rpc('token_settle', { p_actor: user.id, p_packet: body.packet, p_transfer: transfer });
      return json(saved);
    }
    return json({ error: 'Unknown wallet action.' }, 400);
  } catch (error) {
    return json({ error: error instanceof Error ? error.message : 'Wallet request failed.' }, 400);
  }
});
