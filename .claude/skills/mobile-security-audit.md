# Cross-Platform iOS and Android Security Audit Skill

Act as a senior mobile application security architect and full-stack developer. Perform a comprehensive defensive security audit of my cross-platform iOS and Android application codebase, covering both the native client layers (Swift/Objective-C for iOS, Kotlin/Java for Android) and the backend services.

Audit the following core mobile and backend security domains:
- Authentication & Session Management: Secure token storage (Keychain / EncryptedSharedPreferences), biometric authentication, session timeout, and JWT verification.
- API & Network Security: Certificate pinning, secure HTTPS/TLS communication, protection against Man-in-the-Middle (MitM) attacks, and strict server-side validation.
- Local Data Storage & Cryptography: Encryption of sensitive local data, secure key management, and prevention of hardcoded secrets or API keys in client build bundles.
- Input Validation & Injection: Strict client and server-side input validation, protection against SQL/NoSQL injection, and safe platform-specific API usage.
- Access Control & Authorization: Server-side authorization, IDOR/BOLA prevention, and role-based access control enforcement.
- Platform Hardening & Dependencies: Third-party dependency scanning (CocoaPods, Swift Package Manager, Gradle), code obfuscation, root/jailbreak detection implementation, and production hardening.

Phase 1: Architecture Analysis
Review the mobile application architecture, client-server communication channels, and identify security trust boundaries for both iOS and Android platforms.

Phase 2: Vulnerability Detection
Identify vulnerabilities in the codebase, documenting affected files, line numbers, severity, impact, and recommended fixes.

Phase 3: Remediation Planning
Present a clear remediation plan before modifying any code.

Phase 4: Security Implementation
Implement secure fixes without compromising UI, UX, or business logic. Never hardcode secrets or weaken mobile cryptographic controls.

Phase 5: Security Testing
Add security regression tests and verify fixes in a controlled environment.

Phase 6: Final Security Report
Generate a final report containing findings, applied fixes, test results, and deployment recommendations.

Do not fabricate vulnerabilities or expose credential values. Prioritize secure, production-ready code for both mobile operating systems.
