# Token transfer review, 16 November 2026

Reviewed the token wallet's QR generation/scanning, signed identities and device
keys, BLE send/receive state machine, persistent journal, balance reservations,
demo ledger, live service client, Edge handler, SQL settlement, and UI receipts.
The project is now at `/Users/gourav/explor/Raverse-ios`; the former Documents
path no longer exists. Unrelated Home screen edits were preserved.

## Corrections

- Starting a new scan clears the previous recipient. Cancelling a later scan
  no longer navigates back to someone scanned earlier.
- The actual generated/exported QR image includes a four-module white quiet
  zone. The image and Receive screen use the same renderer. Sharing the PNG
  retains that border.
- Simulator sends fail before preparing a debit, so an unsupported Bluetooth
  attempt cannot consume offline availability.
- The BLE envelope is shared with protocol tests, so the simulated exchange
  tests the same Codable message format used by the real transport.

## Automated results

| Suite | Checks | Result |
| --- | ---: | --- |
| Swift protocol, wallet store and demo ledger | 90 | Passed |
| Isolated PostgreSQL accounting and permissions | 58 | Passed |
| Edge handler with substituted Supabase I/O | 25 | Passed |
| WebCrypto/CryptoKit signatures and validation | 24 | Passed |
| Native QR image generation and barcode decoding | 8 | Passed |
| **Total unique checks** | **205** | **Passed** |

Transfer scenarios include signed recipient QR validation, self-send rejection,
invalid and excessive amounts, tampering, wrong project/device/event, message
fragmentation at several MTUs, disk failure, app restart, duplicate delivery,
lost reservation response, lost acknowledgment, pending vs confirmed receipts,
200 → 150 / 0 → 50, sending the remaining 150 to zero, and returning 25 through
the original sender's QR. The bidirectional demo test verifies total credits
remain 200 and forwarding preserves the original event expiry.

The QR image checks decode an actual generated image, its exported PNG and three
rotations. On macOS they use Apple's Vision barcode reader. Inside the simulator
they explicitly use Core Image's QR detector: this iOS 26 simulator's default
Vision request failed to create an inference context, and its CPU-only Vision
request returned no QR result. Core Image decoded the same production-rendered
QR correctly. This is test-runner compatibility; the app still scans with
AVFoundation. Camera permission dialogs and live camera capture are not exercised.

The full iOS simulator build passed. The production Swift protocol/store harness
also ran inside the existing iPhone 17 Pro simulator on iOS 26.0: **90 checks
passed**. The QR image harness ran there with Core Image: **8 checks passed**.
These 98 repeated checks are included in the 205 unique checks above, not added
to that count. The simulator's CryptoKit signature was also verified in Node.

The simulator harness uses two disposable logical wallets, the production signed
message envelope and a simulated framed link. It does not launch the app UI or
claim a camera or Bluetooth transfer between two devices was performed.

## Verification still needed

- Two physical iPhones: camera scan, BLE discovery, pairing/encryption prompts,
  MTU negotiation, interrupted notifications, foreground/background transitions,
  and recovery after delivery without an acknowledgment.
- Hosted Supabase deployment, real authenticated sessions, eligible paid test
  tickets/event policy, and reconnection settlement against that deployment.
  Database/handler tests use isolated test data and substituted I/O.
- Android interoperability after the Android app implements the documented
  matching BLE and signature protocol. No Android source is present here.

A simulator or a simulated protocol exchange does not prove real BLE delivery.
An offline receipt is pending until confirmed. Pending incoming tokens cannot be
spent. The Debug demo confirms through its local test ledger, never Supabase.
Scanning a saved QR alone cannot send tokens to a remote or unavailable phone;
the receiver must be nearby with Receive open and Bluetooth enabled.

The initial 200 demo credits are granted once and expire after seven days.
Reopening the app does not top up spent/expired demo credits. Test fixtures use
fresh disposable accounts; they do not reset the signed-in user's wallet.

## Re-run

```sh
npm install --prefix /private/tmp/ravers-token-tests @electric-sql/pglite
bash scripts/test-token-wallet.sh
```

The runner saves its disposable keys, generated QR and binaries under a unique
`/private/tmp/ravers-token-checks.*` directory and never modifies hosted balances.
