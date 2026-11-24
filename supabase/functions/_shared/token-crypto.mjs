// Shared by the deployed Deno Edge Function and Node's wire-protocol tests.
// P-256 SPKI public keys, PKCS8 private keys, IEEE-P1363 (64-byte) signatures.
export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
export const encoder = new TextEncoder();
export function base64(data) { return btoa(String.fromCharCode(...new Uint8Array(data))); }
export function bytes(text) {
  if (typeof text !== 'string' || text.length > 24000) throw Error('Invalid encoded data.');
  return Uint8Array.from(atob(text), c => c.charCodeAt(0));
}
export function decode(document) {
  if (!document || typeof document.payload !== 'string' || typeof document.signature !== 'string') throw Error('Invalid signed document.');
  return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes(document.payload)));
}
export async function importPublic(key) {
  return crypto.subtle.importKey('spki', bytes(key), { name: 'ECDSA', namedCurve: 'P-256' }, true, ['verify']);
}
export async function importPrivate(key) {
  return crypto.subtle.importKey('pkcs8', bytes(key), { name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign']);
}
export async function signText(text, key) {
  return base64(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, encoder.encode(text)));
}
export async function verifyText(text, signature, key) {
  const sig = bytes(signature);
  return sig.length === 64 && await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, sig, encoder.encode(text));
}
export async function signDocument(payload, key) {
  const encoded = base64(encoder.encode(JSON.stringify(payload)));
  return { payload: encoded, signature: await signText(encoded, key) };
}
export async function verifyDocument(document, key, kind, project) {
  if (!await verifyText(document.payload, document.signature, key)) throw Error('Invalid document signature.');
  const payload = decode(document);
  if (payload.version !== 1 || payload.kind !== kind || payload.project !== project) throw Error('Wrong wallet protocol or project.');
  return payload;
}
export const proofMessage = (nonce, device) => `ravers-token-proof-v1|${nonce}|${device}`;
export const receiptMessage = transfer => `ravers-token-receipt-v1|${transfer.payload}|${transfer.signature}`;
export async function verifyPacket(packet, issuerKey, project) {
  const sender = await verifyDocument(packet.sender, issuerKey, 'identity', project);
  const recipient = await verifyDocument(packet.recipient, issuerKey, 'identity', project);
  const allowance = await verifyDocument(packet.allowance, issuerKey, 'allowance', project);
  const transfer = await verifyDocument(packet.transfer, await importPublic(sender.public_key), 'payment', project);
  for (const field of ['id','sender_id','recipient_id','sender_device_id','recipient_device_id','wallet_id','allowance_id']) {
    if (!UUID.test(transfer[field])) throw Error('Invalid transfer identifier.');
  }
  if (!Number.isSafeInteger(transfer.amount) || transfer.amount < 1 || transfer.amount > 1000000 ||
      !Number.isSafeInteger(transfer.sequence) || transfer.sequence < 1 || transfer.sequence > 2147483647 ||
      typeof transfer.event_id !== 'string' || transfer.event_id.length < 1 || transfer.event_id.length > 500 ||
      sender.user_id !== transfer.sender_id || recipient.user_id !== transfer.recipient_id ||
      sender.device_id !== transfer.sender_device_id || recipient.device_id !== transfer.recipient_device_id ||
      allowance.id !== transfer.allowance_id || allowance.wallet_id !== transfer.wallet_id ||
      allowance.user_id !== transfer.sender_id || allowance.device_id !== transfer.sender_device_id ||
      allowance.event_id !== transfer.event_id || transfer.amount > allowance.amount || sender.user_id === recipient.user_id) {
    throw Error('Payment does not match its identities and allowance.');
  }
  if (!packet.receipt || !await verifyText(receiptMessage(packet.transfer), packet.receipt, await importPublic(recipient.public_key))) {
    throw Error('The receiver has not acknowledged this payment.');
  }
  // Time, current ticket status, revocation, remaining funds and idempotency are
  // checked transactionally in SQL. Do not trust a sender's wall clock.
  return transfer;
}
