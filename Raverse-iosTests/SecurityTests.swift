import Foundation
import Security
import Testing
@testable import Ravers_ios

// MARK: - M1: PinnedSession uses URLSession.shared in DEBUG (Simulator safe)

struct PinnedSessionTests {
    @Test func pinnedSessionIsSharedInDebug() {
        // In DEBUG builds PinnedSession.shared must equal URLSession.shared so
        // Simulator and proxy tools are not broken during development.
        #if DEBUG
        #expect(PinnedSession.shared === URLSession.shared,
                "PinnedSession.shared must be URLSession.shared in DEBUG builds")
        #else
        #expect(PinnedSession.shared !== URLSession.shared,
                "PinnedSession.shared must be the pinned session in Release builds")
        #endif
    }
}

// MARK: - Pinning can never lock users out with missing / placeholder pins
struct PinnedSessionConfigTests {
    @Test func placeholderOrEmptyPinsDoNotEnablePinning() {
        // Real pins are base64 SHA-256 (32 bytes). Until one is set, Release builds must fall back
        // to standard iOS certificate validation instead of rejecting every payment request.
        let real = PinnedSession.pinnedHashes.filter { !$0.hasPrefix("REPLACE_") && Data(base64Encoded: $0)?.count == 32 }
        #expect(PinnedSession.pinningEnabled == !real.isEmpty)
        #expect(!PinnedSession.pinnedHashes.contains { $0.hasPrefix("REPLACE_") },
                "Placeholder pins must not ship")
    }
}

// MARK: - L4: JailbreakDetector returns false on Simulator

struct JailbreakDetectorTests {
    @Test func notJailbrokenOnSimulator() {
        // Simulator always returns false regardless of host machine.
        #if targetEnvironment(simulator)
        #expect(!JailbreakDetector.isJailbroken,
                "JailbreakDetector must return false on Simulator")
        #endif
    }

    @Test func sandboxProbeCannotWriteOutsideSandboxInTests() {
        // Unit tests run in a sandbox — writing to /private should fail.
        let probe = "/private/sandbox_escape_test_\(UUID().uuidString)"
        let escaped = (try? "x".write(toFile: probe, atomically: true, encoding: .utf8)) != nil
        if escaped { try? FileManager.default.removeItem(atPath: probe) }
        #expect(!escaped, "Test process must not be able to write to /private (sandbox regression)")
    }
}

// MARK: - L1: Shipping address stored in Keychain, not UserDefaults

@MainActor
struct AddressKeychainTests {
    private let service = "in.ravers.checkout"
    private let account = "last_address"

    private func deleteKeychainItem() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }

    @Test func addressRoundTripsViaKeychain() throws {
        deleteKeychainItem()
        defer { deleteKeychainItem() }

        let original = ShippingAddress(name: "Test User", phone: "9876543210",
                                       line: "1 Test St", city: "Bengaluru", pincode: "560001")
        AddressKeychain.save(original)

        let loaded = AddressKeychain.load()
        #expect(loaded?.name == original.name)
        #expect(loaded?.phone == original.phone)
        #expect(loaded?.line == original.line)

        // Verify NOT in UserDefaults (security regression: was stored there before)
        #expect(UserDefaults.standard.data(forKey: "raverse.checkout.last_address") == nil,
                "Shipping address must not be stored in UserDefaults")
    }

    @Test func addressSaveIsIdempotent() throws {
        deleteKeychainItem()
        defer { deleteKeychainItem() }

        let first = ShippingAddress(name: "First", phone: "9000000001",
                                    line: "1 A", city: "Mumbai", pincode: "400001")
        let second = ShippingAddress(name: "Second", phone: "9000000002",
                                     line: "2 B", city: "Delhi", pincode: "110001")
        AddressKeychain.save(first)
        AddressKeychain.save(second)

        let loaded = AddressKeychain.load()
        #expect(loaded?.name == "Second", "Second save must overwrite the first")
    }

    @Test func addressLoadReturnsNilWhenAbsent() {
        deleteKeychainItem()
        defer { deleteKeychainItem() }
        #expect(AddressKeychain.load() == nil)
    }
}

// MARK: - M3: BLE token device key uses WhenUnlocked accessibility

@MainActor
struct TokenDeviceKeyAccessibilityTests {
    @Test func tokenDeviceKeyUsesWhenUnlockedThisDeviceOnly() throws {
        // Create a key and read back its kSecAttrAccessible attribute.
        let userID = UUID().uuidString
        let keys = try TokenDeviceKeys(userID: userID, namespace: ".test")
        defer {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "app.ravers.token-device.v1.test",
                                    kSecAttrAccount as String: userID]
            SecItemDelete(q as CFDictionary)
        }

        // Public key should be non-empty (key was created successfully).
        #expect(!keys.publicKey.isEmpty)

        // Verify the accessibility attribute stored in Keychain.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.ravers.token-device.v1.test",
            kSecAttrAccount as String: userID,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        #expect(status == errSecSuccess)
        let attrs = result as? [String: Any]
        let accessibility = attrs?[kSecAttrAccessible as String] as? String
        #expect(accessibility == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String),
                "BLE token key must use WhenUnlockedThisDeviceOnly, not AfterFirstUnlock")
    }
}

// MARK: - Auth: OTP code validation

@MainActor
struct AuthOTPValidationTests {
    private func makeVM() -> AuthViewModel { AuthViewModel(service: AuthStub()) }

    @Test func sixDigitNumericOTPIsValid() {
        let vm = makeVM()
        vm.otp = "123456"
        #expect(vm.isCodeValid)
    }

    @Test func shortOTPIsInvalid() {
        let vm = makeVM()
        vm.otp = "12345"
        #expect(!vm.isCodeValid)
    }

    @Test func alphanumericOTPIsInvalid() {
        let vm = makeVM()
        vm.otp = "12345a"
        #expect(!vm.isCodeValid)
    }

    @Test func emptyOTPIsInvalid() {
        let vm = makeVM()
        vm.otp = ""
        #expect(!vm.isCodeValid)
    }
}

// MARK: - Auth: email validation rejects injection-style inputs

@MainActor
struct AuthEmailValidationTests {
    private func isValid(_ email: String) -> Bool {
        let vm = AuthViewModel(service: AuthStub())
        vm.emailAddress = email
        return vm.isEmailValid
    }

    @Test func validEmailsAreAccepted() {
        #expect(isValid("user@example.com"))
        #expect(isValid("user+tag@sub.domain.co.in"))
    }

    @Test func malformedEmailsAreRejected() {
        #expect(!isValid(""))
        #expect(!isValid("notanemail"))
        #expect(!isValid("@domain.com"))
        #expect(!isValid("user@"))
        #expect(!isValid("user..name@domain.com"))  // double dot
        #expect(!isValid(".user@domain.com"))        // leading dot
        #expect(!isValid("user@domain.com "))        // trailing space (before trim)
    }

    @Test func overlongLocalPartIsRejected() {
        let longLocal = String(repeating: "a", count: 65) + "@example.com"
        #expect(!isValid(longLocal))
    }

    @Test func overlongEmailIsRejected() {
        let longEmail = String(repeating: "a", count: 250) + "@b.com"
        #expect(!isValid(longEmail))
    }
}

// MARK: - Stubs

private final class AuthStub: AuthServicing {
    func authStateChanges() throws -> AsyncStream<AuthState> { AsyncStream { _ in } }
    func sendOTP(to email: String) async throws {}
    func verifyOTP(email: String, code: String) async throws -> UUID { UUID() }
    func signOut() async throws {}
}
