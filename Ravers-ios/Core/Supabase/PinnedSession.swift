import CryptoKit
import Foundation

// MARK: - Certificate Pinning
//
// Pins the Supabase project host by its leaf-certificate public key (SPKI SHA-256 hash).
// All direct URLSession calls in WalletService, GatewayCheckout, and TillStore use
// PinnedSession.shared instead of URLSession.shared.
//
// HOW TO OBTAIN YOUR HASH (run once before shipping):
//   1. openssl s_client -connect kxbvrkociwrhfiifkvru.supabase.co:443 -servername kxbvrkociwrhfiifkvru.supabase.co </dev/null 2>/dev/null \
//        | openssl x509 -pubkey -noout \
//        | openssl pkey -pubin -outform DER \
//        | openssl dgst -sha256 -binary \
//        | base64
//   2. Replace the placeholder string below with the output.
//   3. Repeat for the backup certificate (the next one in the chain or an intermediate CA).
//      Having two pins prevents a lockout when Supabase rotates your leaf cert.
//
// BACKUP PLAN: If your app gets locked out in production (cert changed, hash mismatch),
//   ship an emergency update with the new hash. Keep two pins at all times.

enum PinnedSession {
    // Format: base64(SHA-256(SubjectPublicKeyInfo DER)) — exactly what the openssl command above prints.
    // Pin an intermediate / root CA key (stable for years), never only the leaf: Supabase leaf
    // certificates rotate every few months and a stale leaf-only pin locks every user out.
    // While this set is empty the session uses standard iOS certificate validation (ATS), so a
    // missing or placeholder pin can never break payments in production.
    static let pinnedHashes: Set<String> = []

    /// Pinning is enforced only when at least one real pin is configured.
    static var pinningEnabled: Bool {
        pinnedHashes.contains { !$0.hasPrefix("REPLACE_") && Data(base64Encoded: $0)?.count == 32 }
    }

    // Returns URLSession.shared in DEBUG (so Simulator / Charles proxy still works),
    // and the pinned session in Release.
    static var shared: URLSession {
        #if DEBUG
        return URLSession.shared
        #else
        return pinned
        #endif
    }

    private static let pinned: URLSession = {
        URLSession(configuration: .default, delegate: Delegate(), delegateQueue: nil)
    }()

    private final class Delegate: NSObject, URLSessionDelegate {
        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            var cfError: CFError?
            guard SecTrustEvaluateWithError(trust, &cfError) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            // No real pins configured: the system already validated the chain above.
            guard PinnedSession.pinningEnabled else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let certs: [SecCertificate]
            if #available(iOS 15, *) {
                certs = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
            } else {
                certs = (0..<SecTrustGetCertificateCount(trust)).compactMap {
                    SecTrustGetCertificateAtIndex(trust, $0) // swiftlint:disable:this legacy_multiple
                }
            }
            for cert in certs {
                guard let hash = PinnedSession.spkiHash(of: cert) else { continue }
                if PinnedSession.pinnedHashes.contains(hash) {
                    completionHandler(.useCredential, URLCredential(trust: trust))
                    return
                }
            }
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// SHA-256 of the certificate's SubjectPublicKeyInfo DER, base64 — matches `openssl pkey -pubin -outform DER | openssl dgst -sha256`.
    /// SecKeyCopyExternalRepresentation returns only the raw key, so the ASN.1 SPKI header is prepended.
    static func spkiHash(of cert: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(cert),
              let attrs = SecKeyCopyAttributes(key) as? [String: Any],
              let type = attrs[kSecAttrKeyType as String] as? String,
              let bits = attrs[kSecAttrKeySizeInBits as String] as? Int,
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let header = spkiHeader(type: type, bits: bits) else { return nil }
        return Data(SHA256.hash(data: header + raw)).base64EncodedString()
    }

    private static func spkiHeader(type: String, bits: Int) -> Data? {
        let ec = String(kSecAttrKeyTypeECSECPrimeRandom), rsa = String(kSecAttrKeyTypeRSA)
        if type == ec && bits == 256 {
            return Data([0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                         0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00])
        }
        if type == ec && bits == 384 {
            return Data([0x30, 0x76, 0x30, 0x10, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                         0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x22, 0x03, 0x62, 0x00])
        }
        if type == rsa && bits == 2048 {
            return Data([0x30, 0x82, 0x01, 0x22, 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7,
                         0x0d, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x0f, 0x00])
        }
        if type == rsa && bits == 4096 {
            return Data([0x30, 0x82, 0x02, 0x22, 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7,
                         0x0d, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x02, 0x0f, 0x00])
        }
        return nil
    }
}
