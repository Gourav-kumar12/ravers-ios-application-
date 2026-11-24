import SwiftUI

/// Sign in (Android AuthScreens.kt EmailLoginView): wordmark, then the email step or the code step,
/// sliding between them, over the red Signal background.
struct EmailLoginView: View {
    @Environment(AuthViewModel.self) private var auth
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.openURL) private var openURL

    var body: some View {
        let isCode = auth.step == .code
        ZStack {
            SignalBloomBackground(intensity: 0.8)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AuthWordmark().padding(.bottom, RvSpace.xxxl)
                    ZStack(alignment: .topLeading) {
                        if isCode {
                            AuthCodeStep().transition(stepTransition(forward: true))
                        } else {
                            AuthEmailStep().transition(stepTransition(forward: false))
                        }
                    }
                    .animation(reduced ? .easeInOut(duration: 0.2) : .timingCurve(0.2, 0, 0, 1, duration: 0.4), value: isCode)

                    Button {
                        if let url = URL(string: "https://theravers.app/privacy") { openURL(url) }
                    } label: {
                        Text("You must be 18 or over. By continuing you agree to the RAVERS.IN Terms and Privacy Policy.")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, RvSpace.s)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, RvSpace.xxl)
                    .accessibilityHint("Opens the Privacy Policy")
                }
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, RvSpace.xl)
                .padding(.vertical, RvSpace.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
    }

    private func stepTransition(forward: Bool) -> AnyTransition {
        if reduced { return .opacity }
        // Android: slide a fifth of the width in the direction of travel, plus a fade.
        return .asymmetric(
            insertion: .offset(x: forward ? 80 : -80).combined(with: .opacity),
            removal: .offset(x: forward ? 80 : -80).combined(with: .opacity))
    }
}

// MARK: - Steps

private struct AuthEmailStep: View {
    @Environment(AuthViewModel.self) private var auth

    var body: some View {
        @Bindable var auth = auth
        VStack(alignment: .leading, spacing: RvSpace.xl) {
            AuthStepHeader(eyebrow: "SIGN IN · 01/02", title: "WHAT'S YOUR\nEMAIL?",
                           subtitle: "We'll email you a six-digit code to sign in. No password needed.")
            VStack(alignment: .leading, spacing: RvSpace.s) {
                AuthEmailField(text: $auth.emailAddress, enabled: !auth.isLoading, error: auth.errorMessage) {
                    Task { await auth.login() }
                }
                AuthErrorText(message: auth.errorMessage)
            }
            RvButton("SEND CODE", enabled: auth.isEmailValid, loading: auth.isLoading, symbol: "envelope.fill") {
                Task { await auth.login() }
            }
        }
    }
}

private struct AuthCodeStep: View {
    @Environment(AuthViewModel.self) private var auth

    var body: some View {
        @Bindable var auth = auth
        VStack(alignment: .leading, spacing: RvSpace.xl) {
            AuthStepHeader(eyebrow: "SIGN IN · 02/02", title: "CHECK YOUR\nEMAIL",
                           subtitle: "Enter the six-digit code we sent to \(auth.pendingEmail ?? "your email").")
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow("VERIFICATION CODE", color: Rv.textMuted)
                OTPTextField(otp: $auth.otp, enabled: !auth.isLoading, isError: auth.errorMessage != nil) {
                    Task { await auth.verifyCode() }
                }
                AuthErrorText(message: auth.errorMessage)
            }
            RvButton("VERIFY & CONTINUE", enabled: auth.isCodeValid, loading: auth.isLoading) {
                Task { await auth.verifyCode() }
            }
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let seconds = auth.resendSecondsRemaining(at: ctx.date)
                HStack {
                    TextAction(seconds > 0 ? "Resend code in \(seconds)s" : "Resend code",
                               color: seconds > 0 ? Rv.textDim : Rv.red,
                               enabled: seconds == 0 && !auth.isLoading) {
                        Task { await auth.resendCode() }
                    }
                    Spacer()
                    TextAction("Change email", color: Rv.textMuted, enabled: !auth.isLoading) { auth.changeEmail() }
                }
            }
        }
    }
}

// MARK: - Shared auth pieces

/// The RAVERS.IN wordmark: the square logo art cropped to its lettering (Android Wordmark, 200 x 54).
struct AuthWordmark: View {
    var width: CGFloat = 200
    var body: some View {
        Image("subscription-logo")
            .resizable().scaledToFill()
            .frame(width: width, height: width * 0.27)
            .clipped()
            .accessibilityLabel("RAVERS.IN")
            .accessibilityAddTraits(.isImage)
    }
}

/// Red eyebrow, huge display title, muted subtitle (Android StepHeader).
struct AuthStepHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            Eyebrow(eyebrow, color: Rv.red)
            // Android sets these 44 on 44: tighter than the font's natural leading, so stack the lines.
            VStack(alignment: .leading, spacing: -10) {
                ForEach(Array(title.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                    Text(line).rvStyle(RvType.displayXL).foregroundStyle(Rv.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title.replacingOccurrences(of: "\n", with: " "))
            .accessibilityAddTraits(.isHeader)
            Text(subtitle).rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Inline error with a warning triangle; announced when it appears.
struct AuthErrorText: View {
    let message: String?
    var body: some View {
        if let message {
            HStack(alignment: .top, spacing: RvSpace.s) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14)).foregroundStyle(Rv.red).padding(.top, 2)
                Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .onAppear { UIAccessibility.post(notification: .announcement, argument: message) }
            .onChange(of: message) { _, m in UIAccessibility.post(notification: .announcement, argument: m) }
        }
    }
}

private struct AuthEmailField: View {
    @Binding var text: String
    let enabled: Bool
    let error: String?
    let onGo: () -> Void
    @FocusState private var focused: Bool

    private var stroke: Color { error != nil ? Rv.red : (focused ? Rv.borderStrong : Rv.border) }

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Eyebrow("EMAIL ADDRESS", color: Rv.textMuted)
            HStack(spacing: RvSpace.m) {
                Image(systemName: "envelope").font(.system(size: 17)).foregroundStyle(Rv.textDim)
                    .frame(width: 20).accessibilityHidden(true)
                TextField("", text: $text,
                          prompt: Text("you@gmail.com").font(RvFontFace.body(17, .regular)).foregroundStyle(Rv.textDim))
                    .font(RvFontFace.body(17, .regular))
                    .foregroundStyle(Rv.text)
                    .tint(Rv.red)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focused)
                    .disabled(!enabled)
                    .onSubmit(onGo)
                    .accessibilityLabel("Email address")
                    .accessibilityValue(error.map { "\(text). Error: \($0)" } ?? text)
            }
            .padding(.horizontal, RvSpace.l)
            .frame(height: 60)
            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0.opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(stroke, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

#Preview {
    EmailLoginView()
        .environment(AuthViewModel())
}

