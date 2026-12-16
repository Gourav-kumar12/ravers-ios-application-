import Foundation

// Lightweight jailbreak detection. Returns true when jailbreak indicators are found.
//
// This is a warning, not a hard block — hard blocks are trivially bypassed on
// jailbroken devices. The goal is to inform the user that the device's security
// guarantees (Keychain, Secure Enclave) may be weaker than expected.
//
// Only active in Release builds and on a real device (not Simulator).

enum JailbreakDetector {
    static var isJailbroken: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return fileSystemCompromised || sandboxEscapePossible
        #endif
    }

    // Known jailbreak tool paths.
    private static let suspiciousPaths: [String] = [
        "/Applications/Cydia.app",
        "/Applications/Sileo.app",
        "/Applications/Zebra.app",
        "/Applications/Installer.app",
        "/Library/MobileSubstrate/MobileSubstrate.dylib",
        "/usr/bin/sshd",
        "/usr/sbin/sshd",
        "/usr/libexec/cydia",
        "/etc/apt",
        "/private/var/lib/cydia",
        "/private/var/lib/apt",
    ]

    private static var fileSystemCompromised: Bool {
        suspiciousPaths.contains { FileManager.default.fileExists(atPath: $0) }
    }

    // A sandboxed app cannot write outside its container.
    // If this succeeds, the sandbox has been broken.
    private static var sandboxEscapePossible: Bool {
        let probe = "/private/jailbreak_probe_\(UUID().uuidString)"
        do {
            try "probe".write(toFile: probe, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: probe)
            return true
        } catch {
            return false
        }
    }
}
