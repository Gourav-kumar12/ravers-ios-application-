# Ravers tokens, protocol version 1

Use this contract in Android alongside the iPhone implementation. BLE is
standard GATT, not Apple Multipeer Connectivity. Supported hardware must support
the required central/peripheral roles and BLE advertising. Both apps stay open.

## QR and identity

Personal Receive QR: `ravers-token:v1:` followed by standard base64 of UTF-8 JSON
`{ "payload": "BASE64", "signature": "BASE64" }`. The inner payload is the
server-signed identity with `version`, `kind: identity`, `project` (Supabase host),
`user_id`, stable `receiver_id`, `device_id`, `public_key`, `display_name` and
`expires_at` (integer Unix seconds). Certificates currently refresh online with
a 30-day validity. The personal receiver ID is stable; the certificate/QR can
refresh. The QR contains no balance, auth token or private key.

Trust the issuer public key obtained over authenticated HTTPS from the app's
configured project. Never trust an issuer key supplied inside someone else's QR.
Reject wrong-project, invalid-signature, expired and self-payment QR codes.

## Cryptography

ECDSA P-256 with SHA-256. Public keys are standard base64 SPKI DER. Signatures
are standard base64 IEEE-P1363, exactly 64 bytes (`r || s`). Java/Kotlin's
`SHA256withECDSA` commonly returns ASN.1 DER; convert DER to/from fixed-width
32-byte `r` and `s` at the protocol boundary. CryptoKit uses `rawRepresentation`.

Signed document: encode the payload JSON as UTF-8, base64 it, and sign the UTF-8
bytes of that **base64 string**. Preserve the exact payload and signature strings
when forwarding; do not reserialize the inner JSON or sort its keys.
Use lowercase UUID strings. Dates in signed documents are integer Unix seconds.
`kind` and `project` are included in every signed payload to separate domains.

Payment packet:

```json
{
  "sender": { "payload": "...", "signature": "..." },
  "recipient": { "payload": "...", "signature": "..." },
  "allowance": { "payload": "...", "signature": "..." },
  "transfer": { "payload": "...", "signature": "..." },
  "receipt": "receiver-signature-after-durable-save"
}
```

The signed transfer payload contains `version:1`, `kind:payment`, `project`, `id`,
`sender_id`, `recipient_id`, both `sender_device_id` and `recipient_device_id`,
`wallet_id`, `event_id`, `allowance_id`, integer `amount` and positive `sequence`.
Allowance fields are specified by `_shared/token-crypto.mjs` and Swift
`TokenAllowance`; the server signs them after reserving funds transactionally.

## GATT

Service: `CB87B789-CEB9-4A76-83AA-C8B0C13E5501`.
Sender → receiver characteristic: `...5502`, write with response, encrypted write
permission. Receiver → sender characteristic: `...5503`, encrypted notifications.
On Android require encryption for the notification CCCD as well and handle
bonding/pairing. Never assume a fixed MTU or send more than the negotiated limit.

The receiver advertises this service and optionally local name
`RV-` + the first 12 characters of its device UUID. The name is only a discovery
hint; it is not authenticated. The sender connects, discovers both characteristics
and subscribes to notifications. Serve one sending central at a time.

Every message is UTF-8 JSON preceded by a 4-byte **big-endian unsigned byte
length**. Maximum JSON size: 32,768 bytes. Split frames into negotiated-size
chunks. Buffer partial headers/payloads, reject invalid/oversized lengths, wait
for write responses and notification backpressure. Reset framing on disconnect.

1. Sender writes `{ "type":"challenge", "nonce":"fresh UUID", "device_id":"scanned device" }`.
2. Receiver notifies `{ "type":"proof", "nonce":"same", "device_id":"same", "signature":"..." }`.
   Sign `ravers-token-proof-v1|NONCE|DEVICE_ID`. Verify with the scanned identity's
   public key before sending payment. Never reuse a connection challenge.
3. Sender durably stores the payment, then writes `{ "type":"payment", "packet":{...} }`.
4. Receiver validates signatures, identities, scope, allowance time/amount and
   local duplicates. It saves the pending packet before replying.
5. Receiver signs the UTF-8 string
   `ravers-token-receipt-v1|TRANSFER_PAYLOAD_BASE64|TRANSFER_SIGNATURE_BASE64` and
   notifies `{ "type":"receipt", "transfer_id":"...", "signature":"..." }`.
6. Sender verifies and saves the receipt before showing delivered/pending status.

Errors use `{ "type":"error", "error":"message" }`. Disconnecting or timing out
does not refund an uncertain outgoing record. Resend the same ID/content; the
receiver returns its existing receipt. A reused ID with changed content or a
reused allowance sequence is rejected. Keep unconfirmed outgoing funds reserved.

## Backend API

POST `/functions/v1/token-wallet`, JSON, `Authorization: Bearer USER_ACCESS_TOKEN`
and the project's publishable `apikey`. Never send a service key from a phone.

- `bootstrap`: `device_id`, `public_key`. Returns `identity`, `issuer_key` and
  `snapshot` containing own `wallets`, signed `allowances` and own `transfers`.
- `reserve`: `device_id`, `wallet_id`, whole-token `amount`, stable `request_id`.
  Retry a lost response with identical fields/ID. Returns `document` and `spent`.
- `settle`: `packet` with valid receiver receipt. Either participant may submit.
  Returns the stored transfer, `confirmed` or `rejected`, with a reason.

Register each Android device's own signing public key online. Never copy the
iPhone's private key. Keep device keys in Android Keystore, journal per account
with atomic durable writes, and make balance changes only from server results.
All amounts are Ravers credits, not currency. Received credits keep the original
event and fixed expiry across further transfers. They cannot fund another event.

Interoperability fixtures are generated by `supabase/tests/token-crypto.test.mjs`.
`scripts/TokenProtocolChecks.swift` verifies those signatures in CryptoKit and
exports a Swift signature which Node/WebCrypto verifies in the reverse direction.
These tests verify serialization/signatures, not physical Android BLE behavior.
