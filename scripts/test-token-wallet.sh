#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
artifact_dir="${TOKEN_TEST_ARTIFACTS:-$(mktemp -d /private/tmp/ravers-token-checks.XXXXXX)}"
mkdir -p "$artifact_dir"
export PGLITE_MODULE="${PGLITE_MODULE:-/private/tmp/ravers-token-tests/node_modules/@electric-sql/pglite/dist/index.js}"
if [[ ! -f "$PGLITE_MODULE" ]]; then
    echo 'Missing isolated database dependency. Run:' >&2
    echo 'npm install --prefix /private/tmp/ravers-token-tests @electric-sql/pglite' >&2
    exit 1
fi
TOKEN_FIXTURE="$artifact_dir/fixture.json" node supabase/tests/token-crypto.test.mjs
TOKEN_FIXTURE="$artifact_dir/fixture.json" node supabase/tests/token-handler.test.mjs
node supabase/tests/token-wallet.test.mjs
xcrun swiftc -parse-as-library -D DEBUG -swift-version 5 \
    -module-cache-path "$artifact_dir/module-cache" \
    Ravers-ios/Features/Tokens/TokenModels.swift \
    Ravers-ios/Features/Tokens/TokenCrypto.swift \
    Ravers-ios/Features/Tokens/TokenJournalStore.swift \
    Ravers-ios/Features/Tokens/TokenWalletStore.swift \
    Ravers-ios/Features/Tokens/TokenDemoWalletService.swift \
    scripts/TokenProtocolChecks.swift -o "$artifact_dir/protocol-checks"
"$artifact_dir/protocol-checks" "$artifact_dir/fixture.json" "$artifact_dir/swift-signature.json"
SWIFT_SIGNATURE="$artifact_dir/swift-signature.json" SWIFT_FIXTURE="$artifact_dir/fixture.json" \
    node supabase/tests/token-crypto.test.mjs
xcrun swiftc -parse-as-library -swift-version 5 \
    -module-cache-path "$artifact_dir/module-cache" \
    Ravers-ios/Features/Tokens/TokenModels.swift \
    Ravers-ios/Features/Tokens/TokenQRCodeRaster.swift \
    scripts/TokenQRImageChecks.swift -o "$artifact_dir/qr-image-checks"
"$artifact_dir/qr-image-checks" "$artifact_dir/fixture.json"
echo "Token checks passed. Test artifacts: $artifact_dir"
echo 'This tests QR images and simulated protocol/accounting, not physical Bluetooth or hosted Supabase.'
