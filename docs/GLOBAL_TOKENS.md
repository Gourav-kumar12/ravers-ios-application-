# Global Ravers tokens

## Automatic funding upgrade

The latest app removes manual top-up requests and admin payment-review controls.
Token administration now manages receiver permissions. Add Tokens starts a secure
checkout and checks the payment status; it never credits an amount entered by the
user without a server-confirmed payment.

**Gateway setup is still required.** The `token-topup` Edge Function and its
provider credentials/webhook must be connected before this checkout can collect
money. The app shows an unavailable message until that service exists. No real
payments were made during development.

`202611160004_automatic_token_topups.sql` is the prepared, independently tested
upgrade for the payment backend. It has not been applied to the hosted project
yet. It binds provider checkout/payment IDs to a user and amount, credits each
captured INR payment once, handles late success/failure notifications, and
revokes app access to manual request/approval RPCs. Only the trusted service role
can call the funding functions. Receiver approval stays admin-controlled.

The Edge Function contract is `POST /functions/v1/token-topup` with authenticated
actions `create` (`id`, whole-token `amount`) and `status` (`id`). It returns the
owner's top-up record with `checkout_url` and `funding_source='gateway'`. The
provider adapter must authenticate the session, create/recover checkout
idempotently, verify raw webhook signatures and a fully captured provider payment,
then call `global_token_confirm_gateway_topup`. Match the persisted checkout,
payment ID, INR currency and amount in paise; never trust a client callback as
proof of payment. API keys and webhook secrets belong only in server secrets.

Run `node supabase/tests/automatic-token-topups.test.mjs` for the isolated upgrade
checks. The original manual-funding sections below document the previously
deployed version and are superseded by this upgrade once gateway setup is complete.

## Deployment verification, 16 November 2026

The schema was applied to project `kxbvrkociwrhfiifkvru`. Live checks confirmed
nine tables with RLS enabled, no anonymous wallet RPC access, no direct client
balance writes, no client execution of the internal account helper, and all six
profile counter columns. Both accounts in `setup_global_token_admins.sql` were
verified in `auth.users` and registered as token administrators after explicit
confirmation. No cashier receiving permission or real-value catalog was seeded.
The iOS simulator build succeeded; 80 isolated database checks passed. Physical
camera scanning and real payment verification still require device/operator tests.

The live app now uses `GlobalTokenStore`, not the legacy demo/event wallet.
Vault → RAVERS opens one global wallet. Users request top-ups at ₹1 per token;
only administrators can confirm independently verified payments. No credit is
created when a request is submitted. Profile → Receive tokens appears only for
approved, verified accounts. Profile → Token administration appears only for
token administrators.

## Deploy

Apply these migrations in order to the same Supabase project configured in the app:

1. `202611160001_global_tokens.sql`
2. `202611160002_token_checkout.sql`
3. `202611160003_token_profile_totals.sql`

Alternatively, `supabase/deploy_global_token_schema.sql` applies those three
migrations atomically without assigning roles. `supabase/deploy_global_tokens.sql`
also includes the explicitly requested administrator setup. Apply role changes
only to the intended project and verified accounts.

The existing commerce/profile migrations are prerequisites. These scripts are
transactional and can be rerun. They do not delete, copy, convert or overwrite
balances in the existing `wallet` schema or the old event-token tables. Those
systems have different accounting/expiry rules and require explicit reconciliation
before any balance migration. The new global balance starts at zero.

No Edge Function deployment or service-role key in the iOS app is required:
authenticated Postgres RPCs perform permission checks and atomic accounting.
All new tables enable RLS and deny direct client reads/writes; scoped RPCs return
only the caller's data (or admin-only reports). This follows Supabase's
[database function security guidance](https://supabase.com/docs/guides/database/functions).

### Register the first administrator

Only a trusted Supabase project operator can bootstrap administration. In SQL
Editor, substitute the intended person's **verified sign-in email**:

For the two emails requested in this task, use `supabase/setup_global_token_admins.sql`
after the migrations. Its final query reports whether each account exists, is
verified and was registered. It does not create users or bypass email verification.

For other explicitly authorized administrators:

```sql
insert into public.token_admins(user_id)
select id from auth.users
where lower(email)=lower('YOUR_VERIFIED_ADMIN_EMAIL')
  and email_confirmed_at is not null and not coalesce(is_anonymous,false)
on conflict do nothing;
```

Check that exactly the intended account is registered. No first user is
automatically made admin; profile metadata cannot grant this role. No recipient
or administrator is seeded by the migrations.

### Approve a cashier

Sign in to the app as a registered token administrator. Go to Profile → Token
administration. Enter the cashier's verified email **or** user UUID, choose
Allow receiving tokens, and save. Use Revoke receiving to remove it. Users must
have signed in and verified their email first. Email search uses `auth.users`,
not the editable contact email in a profile. Approval attaches to the permanent
user UUID. A cashier is not made an administrator.

For dashboard-only operation, use a verified admin session to call
`global_token_set_receiver(p_identifier,p_enabled)`, or edit
`public.token_receiver_approvals` as the project operator. A raw SQL Editor
session has no `auth.uid()`; admin RPCs intentionally reject it. The application
supplies the actual signed-in session.

### Confirm top-ups

Users go to Vault → RAVERS → Add tokens and request an amount. Administrators
review pending requests in Profile → Token administration, independently verify
payment, and enter its unique payment reference. Confirmation atomically credits
the requested amount and records the ledger/audit entries. Reusing a payment
reference for a different top-up is rejected. Repeating the same confirmation
does not credit twice. Requests can also be rejected or cancelled.

This is a manual review workflow, not an integrated bank/card collection screen.
Payment instructions and external verification remain the administrator's job.

## Sender QR and receipt

1. Sender enters a whole-token amount and 1, 5, 10 or 15 minutes in Vault → Send.
2. Server locks the account, expires old holds, checks available funds and reserves
   the requested amount. Only then does it issue an unguessable payment QR.
3. Approved cashier opens Profile → Receive tokens and scans the sender's QR.
4. Server returns a preview. Cashier checks the sender UUID/amount and confirms.
5. In one transaction the server rechecks approval, expiry and payment status,
   debits the sender, credits the cashier and records both ledger entries.

Both devices must be online. This replaces offline Bluetooth settlement for the
global wallet. A QR is a bearer payment instruction: keep it private and show it
only to the intended cashier. One QR pays its full amount once. A subsequent
payment requires a fresh QR and a fresh balance check.

The sender's QR screen polls status while active. Pending QRs are also restored
from the server after app restart. Timeouts are not treated as payment success.
Mutation request IDs survive retries/restarts for top-up/QR creation. Confirming
or cancelling an already settled QR never changes its balance again. Expiry and
cancellation release holds without debiting the balance. Expiry is reconciled
whenever the wallet is read, used or scanned; no scheduled job is needed to make
funds spendable. Incoming QR preview and confirmation both check receiver access.

## Ticket/product checkout

Both checkout screens have Pay with Ravers tokens. Payment, stock update and
order/ticket confirmation commit together. A failed transaction changes none of
them. Prices and entitlement flags come from an **administrator-maintained**
`public.token_catalog`, not a product/event JSON supplied by a phone.

Publish real catalog rows before enabling sales. The repository currently uses
sample product and relative-date event feeds; migrations deliberately do not
create sellable real-value inventory from those samples. Unconfigured items fail
with a clear availability message and no debit. Every product/ticket offered for
token purchase must have a matching trusted catalog row:

- Product: `kind='product'`, `item_id=product.id`, `variant_id=''`, price in whole
  tokens, `snapshot` is the full Codable Product JSON. Its `id` and `price` must
  match the row; optional stock is the total across sizes.
- Ticket: `kind='ticket'`, `item_id=event.id`, `variant_id=tier.id`, price in whole
  tokens, `snapshot={"event": <full Event JSON>, "tier": <full Pass JSON>}`.
  Set `ends_at` to the real sales deadline and stock to real available capacity.
  Encode the event's date as ISO-8601. The event/tier IDs and tier price must match.

Only project operators or the trusted service backend may edit the catalog.
Keep displayed catalog prices/dates synchronized with these canonical records.
There is no client RPC for publishing prices or inventory.

## Dashboard reporting

- `token_accounts`: verified account email, global balance, reserved balance and
  totals added/sent/received/spent.
- `token_receiver_approvals`: recipient user ID/email, enabled state, approving
  administrator and timestamp.
- `token_receiver_summary`: receiver approval plus balance/received totals.
- `token_topups`: pending/confirmed/rejected/cancelled requests and verified
  payment reference/reviewer.
- `token_payment_intents`: sender/recipient, amount, expiry and final state.
  The secret column is sensitive and is never returned for incoming/history rows.
- `token_account_ledger`: signed amount, reference and balance after each entry.
- `token_purchases`: idempotent purchase requests and saved order/ticket results.
- `token_admin_audit`: receiver permission and top-up review changes.
- `profiles`: protected `token_balance`, `token_reserved`, `token_total_added`,
  `token_total_sent`, `token_total_received`, `token_total_spent`, synchronized in
  the same transaction. Normal profile edits cannot alter these counters.

## Verification

```sh
npm install --prefix /private/tmp/ravers-global-token-tests @electric-sql/pglite
node supabase/tests/global-tokens.test.mjs
```

Tests run in an isolated PostgreSQL-compatible database and cover admin-only
approval, email matching, self-escalation denial, profile counter protection,
manual top-up verification, duplicate requests/scans, wrong receiver, revocation,
self-pay rejection, insufficient funds, exact-balance payments, expiry/cancel
release, accounting rollback, canonical purchase prices, stock and retry safety.
They do not exercise hosted Supabase, a physical camera or simultaneous real
Postgres connections. Validate those with dedicated test accounts after deployment.
