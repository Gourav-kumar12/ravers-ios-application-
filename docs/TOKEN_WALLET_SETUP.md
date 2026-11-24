# Ravers event token wallet

Implemented: Vault → RAVERS → personal Receive QR, Scan & Pay, event balances,
device-specific offline preparation, BLE exchange, durable pending history,
server settlement and confirmation/rejection receipts. Credits are not INR.

## Try 200 dummy tokens immediately (Debug builds)

Open Vault → RAVERS. Debug builds default to a clearly marked local demo wallet,
credit 200 test tokens once and prepare them for offline sending. The flask menu
switches between the demo and live wallets. Reopening the demo preserves its
remaining balance; it does not grant another 200.

Both physical phones must run the updated Debug app in Demo mode, signed in as
different users. On the receiver open Receive. On the sender use Scan & Pay,
choose the Demo credits wallet, enter (for example) 50 and send. The sender's
200 becomes 150; the receiver gets a separate received-demo balance of 50. If
the receiver also loaded its initial 200, those initial credits remain separate.

This mode uses the actual QR validation, signing, BLE framing/proof/receipt
exchange and persistent journals. It uses a **local demonstration ledger**, not
Supabase. The receipt says **Demo transfer complete** and explicitly states that
no server settlement or real payment occurred. It can demonstrate nearby
delivery; it cannot validate hosted accounting or network synchronization.
The public test issuer is compiled only under `DEBUG`, the project scope is
`demo.ravers.local`, and keys/journals/ledgers use separate namespaces. Live QR
codes and demo QR codes cannot be mixed. Release builds have no demo issuer,
dummy-credit control or automatic demo mode.

## Deploy the backend

Apply `supabase/migrations/202611060001_token_wallet.sql` once using the project's
SQL Editor. It assumes the existing repository's `profiles` and commerce
`tickets` schema. It creates only `token_*` tables/functions and does not change
existing tickets or payments. Inspect any existing `token_*` objects before
applying; do not drop or replace customer data. The SQL is transactional.

Deploy from the repository root using the official Supabase CLI:

```sh
npx supabase login
npx supabase functions deploy token-wallet --project-ref YOUR_PROJECT_REF --use-api
```

Alternatively, with a management access token set locally as
`SUPABASE_ACCESS_TOKEN`, run
`node scripts/deploy-token-wallet.mjs YOUR_PROJECT_REF`. This checks the existing
schema, applies the additive migration and invokes the official CLI. If the
migration was already installed, review it and use `--function-only` to deploy
only the function. The script never drops existing tables or stores credentials.

`supabase/config.toml` disables the legacy gateway JWT check for this one function.
The handler independently validates the supplied access token with
`auth.getUser()`, requires a verified, non-anonymous account and checks transfer
ownership. It never accepts a client-supplied actor/user ID for privileged calls.
All privileged SQL functions are executable only by `service_role`; RLS permits
users to read only their own wallet records. The iOS app contains no service key.

The issuer key is generated on the backend on first authenticated use and saved
in `token_issuer_keys`, which app users cannot read or write. Only the public key
leaves the server. Concurrent Edge isolates reuse the persisted key. Deployments
can instead set both `TOKEN_ISSUER_PRIVATE_KEY` (base64 PKCS8 P-256) and
`TOKEN_ISSUER_PUBLIC_KEY` (base64 SPKI P-256) as Edge secrets. Do not rotate/delete
issuer keys while offline records remain redeemable; issuer-key rotation with
historical public keys requires a separate migration/protocol version.

## Configure actual events before granting credits

Only a trusted admin/payment backend may insert `token_event_policies`:

- `event_id` must match the actual purchased ticket's event.
- `ends_at` is the ticket-token expiry, including the correct time zone.
- `ticket_tokens` is the credit entitlement (default 500).
- `received_expires_at` is a fixed expiry for received credits of this event.
  Set it to the event close if receipt credits also end then, or an explicitly
  chosen later time for the receiver grace period. These credits never change
  event and cannot be converted to another event's credits.
- `redemption_ends_at` is the server cutoff for submitting the event's original
  offline allowances. It must be after event close.
- `offline_limit` caps one prepared allowance (default 500).

There are deliberately no production event fixtures or invented balances.
Only `paid` tickets in `Confirmed`/`Used` state receive one grant per ticket.
The existing checkout stores payment requests as `pending`; a real payment
backend must confirm them before tokens are issued. Never change real payments
to `paid` merely to test this feature.

## Offline rules

Activate the wallet and prepare an allowance while online. Funds are reserved
server-side and bound to one device. Preparing isn't an additional credit.
The maximum single payment is the remaining amount in one allowance; separate
allowances are not combined. Allowances expire within 24 hours or earlier at the
wallet expiry. Unused funds cannot be released until the signed redemption
window ends, because another phone may already hold a payment against them.

The receiver opens My Receive QR and stays in the foreground. The sender scans,
checks the signed recipient name, selects an event wallet, enters whole tokens
and confirms Send. Bluetooth proves the receiver owns the QR's device key.
The sender persists the debit reservation before transmitting; the receiver
persists the packet and signs a receipt before acknowledging it. An interrupted
retry reuses the original transfer ID. Unknown delivery stays reserved.

Both phones can submit the acknowledged packet, so the receiver can settle even
if the sender stays offline. Database locks, a transfer primary key, a unique
confirmed allowance/sequence pair and one SQL transaction protect settlement.
Incoming tokens are never spendable until confirmed. A locally restored receipt
does not count as server confirmation. Only confirmed transfers show the success
screen and success haptic; delivered offline transfers show pending verification.

Signatures do not prevent a compromised device from spending an offline
allowance with several recipients. The server rejects conflicts or overspend;
recipients accept that risk until settlement. A phone clock cannot prove when
an offline payment occurred. The backend accepts otherwise-valid reserved
payments only within the published redemption window, rather than trusting a
sender timestamp. A refunded/cancelled ticket or revoked device is rejected.

Received tokens retain their original event and fixed expiry when forwarded.
Ticket expiry hides unused spendable tokens but preserves history and funds
reserved for still-redeemable payments. Expiration is enforced during wallet
operations even without a scheduled cleanup job.

The journal uses atomic file writes, iOS file protection, per-user files,
device-only Keychain keys and backup exclusion. A missing/corrupt journal locks
offline sending instead of silently recreating an allowance. This reduces
accidental reset/reinstall replay but is not tamper-proof hardware storage.

Sync runs on connectivity changes, wallet refresh and foreground activation.
iOS decides whether a suspended app can run; no instant background-sync or push
delivery guarantee is made. APNs notifications are not configured by this change.

## Automated checks

Run the complete suite on macOS with Xcode installed:

```sh
npm install --prefix /private/tmp/ravers-token-tests @electric-sql/pglite
bash scripts/test-token-wallet.sh
```

The runner tests production Swift stores, the production BLE message envelope and
framing with a simulated link, the shared QR renderer with Apple's native barcode
reader, and isolated PostgreSQL/Edge-handler accounting. It also tests 200 → 150,
sending the remaining balance to zero, a lost acknowledgment retry, and returning
25 through the original sender's QR. It does not simulate CoreBluetooth's radio,
pairing or delegate timing. See `TOKEN_WALLET_REVIEW.md` for results and limits.


Install the isolated database test dependency outside the repository:

```sh
npm install --prefix /private/tmp/ravers-token-tests @electric-sql/pglite
PGLITE_MODULE=/private/tmp/ravers-token-tests/node_modules/@electric-sql/pglite/dist/index.js node supabase/tests/token-wallet.test.mjs
TOKEN_FIXTURE=/private/tmp/ravers-token-fixture.json node supabase/tests/token-crypto.test.mjs
TOKEN_FIXTURE=/private/tmp/ravers-token-fixture.json node supabase/tests/token-handler.test.mjs
xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path /private/tmp/ravers-token-modulecache Ravers-ios/Features/Tokens/TokenModels.swift Ravers-ios/Features/Tokens/TokenCrypto.swift Ravers-ios/Features/Tokens/TokenJournalStore.swift Ravers-ios/Features/Tokens/TokenWalletStore.swift scripts/TokenProtocolChecks.swift -o /private/tmp/ravers-token-protocol-checks
/private/tmp/ravers-token-protocol-checks /private/tmp/ravers-token-fixture.json /private/tmp/ravers-token-swift-signature.json
SWIFT_SIGNATURE=/private/tmp/ravers-token-swift-signature.json SWIFT_FIXTURE=/private/tmp/ravers-token-fixture.json node supabase/tests/token-crypto.test.mjs
```

To also run the 200 → 150 / 0 → 50 demo checks, add `-D DEBUG` to the Swift
compilation command and include
`Ravers-ios/Features/Tokens/TokenDemoWalletService.swift` before the test script.

The fixture contains fresh disposable test keys. It is not a production signing
configuration. Tests never connect to the hosted project or modify real balances.

## Physical-device acceptance

Use two physical iPhones with different verified accounts and configured test
event entitlements in a development project. Activate both wallets online, then
prepare a sender allowance. Disable Wi-Fi and mobile data in Settings, leaving
Bluetooth on. Open Receive on one device, scan on the other and send. Check the
sender's offline availability, receiver's pending receipt and restart both apps.
Reconnect only the receiver and verify exactly one debit/credit and confirmed
history on the server; reconnect the sender and verify it reconciles too.

Also test camera/Bluetooth denial, Bluetooth off, app backgrounding, interrupted
writes/notifications, pairing prompts, lost acknowledgments and identical retry,
expired QR/allowance, a cancelled ticket, another event's wallet and an account
switch. The Simulator can test UI/QR/protocol logic, but not real BLE exchange.
Android interoperability requires implementing and running the matching Android
transport; see `TOKEN_BLE_PROTOCOL.md`. No Android source is present here.
