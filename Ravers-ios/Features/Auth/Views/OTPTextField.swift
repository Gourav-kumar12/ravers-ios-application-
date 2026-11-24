import SwiftUI

/// Segmented six-digit code input (Android OTPTextField). A real, invisible text field owns input so
/// one-time-code autofill and paste keep working; the six mono cells only render its value.
struct OTPTextField: View {
    @Binding var otp: String
    var enabled = true
    var isError = false
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            TextField("", text: $otp)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($focused)
                .foregroundStyle(.clear)
                .tint(.clear)
                .disabled(!enabled)
                .onSubmit(onSubmit)
                .accessibilityLabel("Six-digit verification code")
                .accessibilityValue("\(otp.count) of 6 digits entered" + (isError ? ". Code not accepted" : ""))
                .onChange(of: otp) { _, value in
                    // Digits only, capped at 6: guards paste, hardware keyboards and autofill.
                    let cleaned = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    if cleaned != otp { otp = cleaned }
                }

            HStack(spacing: RvSpace.s) {
                ForEach(0..<6, id: \.self) { index in
                    OTPCell(digit: digit(at: index),
                            active: focused && index == min(otp.count, 5),
                            isError: isError)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { focused = true }
    }

    private func digit(at index: Int) -> Character? {
        guard index < otp.count else { return nil }
        return otp[otp.index(otp.startIndex, offsetBy: index)]
    }
}

private struct OTPCell: View {
    let digit: Character?
    let active: Bool
    let isError: Bool

    private var stroke: Color {
        if isError || active { return Rv.red }
        return digit != nil ? Rv.borderStrong : Rv.border
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.s)
        ZStack {
            if let digit {
                Text(String(digit))
                    .font(RvFontFace.body(28, .medium).monospacedDigit())
                    .foregroundStyle(Rv.text)
            } else if active {
                Rectangle().fill(Rv.red).frame(width: 14, height: 2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .background(shape.fill(digit != nil ? Rv.surface : Rv.surface0.opacity(0.85)))
        .overlay(shape.stroke(stroke, lineWidth: active ? 1.5 : 1))
        .animation(.easeOut(duration: 0.15), value: stroke)
    }
}
