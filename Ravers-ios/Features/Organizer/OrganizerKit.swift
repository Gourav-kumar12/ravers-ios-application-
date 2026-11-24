import SwiftUI

// Organizer-only building blocks that the shared kit (Core/Kit) doesn't have yet, ported from Android:
// RaveTokenSymbol / RaveTokenAmount (core/components/RaveTokens.kt), SelectChip, LabeledField
// (features/profile/ProfileComponents.kt), RvConfirmDialog and the receive keypad.

// MARK: - Rave Tokens

enum OrgTokens {
    /// Indian grouping without a currency sign: 1,23,456.
    static func number(_ n: Int) -> String { Fmt.number(n) }
    static func unit(_ n: Int) -> String { abs(n) == 1 ? "TOKEN" : "TOKENS" }
    static func label(_ n: Int) -> String { "\(number(n)) \(unit(n))" }
}

/// The app's "AV" mark: two interlocking signal-red triangles (Android ic_brand_mark, 108 canvas).
private struct BrandMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 108
        let ox = rect.midX - 54 * s, oy = rect.midY - 54 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var path = Path()
        path.move(to: p(27.55, 67)); path.addLine(to: p(42.5, 41)); path.addLine(to: p(57.45, 67)); path.closeSubpath()
        path.move(to: p(50.3, 41)); path.addLine(to: p(80.45, 41)); path.addLine(to: p(65.5, 67)); path.closeSubpath()
        return path
    }
}

/// The Rave Token symbol: the red "AV" mark on a dark coin with a red rim.
struct RaveTokenSymbol: View {
    var size: CGFloat = 20
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Rv.surface2, Rv.background], center: .center, startRadius: 0, endRadius: size / 2))
            BrandMarkShape().fill(Rv.red).scaleEffect(1.45)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(LinearGradient(colors: [Rv.red, Rv.redDeep], startPoint: .topLeading, endPoint: .bottomTrailing),
                                       lineWidth: max(1, size / 14)))
        .accessibilityHidden(true)
    }
}

/// A Rave Token amount: coin, number, then the unit in mono, baseline-aligned.
struct RaveTokenAmount: View {
    let amount: Int
    var numberStyle: RvTextStyle = RvType.price
    var unitStyle: RvTextStyle = RvType.monoS
    var color: Color = Rv.text
    var unitColor: Color = Rv.textMuted

    var body: some View {
        HStack(spacing: RvSpace.xs) {
            RaveTokenSymbol(size: min(40, max(14, numberStyle.size * 0.9))).padding(.trailing, RvSpace.xxs)
            HStack(alignment: .firstTextBaseline, spacing: RvSpace.xs) {
                Text(OrgTokens.number(amount)).rvStyle(numberStyle).foregroundStyle(color).lineLimit(1)
                Text(OrgTokens.unit(amount)).rvStyle(unitStyle).foregroundStyle(unitColor).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(OrgTokens.label(amount))
    }
}

// MARK: - Inputs

/// Selectable pill (Android SelectChip): red when selected, 48pt tall.
struct OrgSelectChip: View {
    let text: String
    let selected: Bool
    let action: () -> Void
    init(_ text: String, selected: Bool, action: @escaping () -> Void) { self.text = text; self.selected = selected; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(text).rvStyle(RvType.label).foregroundStyle(selected ? Rv.onRed : Rv.text).lineLimit(1)
                .padding(.horizontal, 16).frame(minHeight: 40)
                .background(Capsule().fill(selected ? Rv.red : Rv.overlay))
                .overlay(Capsule().stroke(selected ? Rv.red : Rv.border))
                .frame(minHeight: RvSpace.touch).contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.95))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// A labelled field (Android LabeledField): eyebrow label over a dark 52pt box with a hairline that brightens on focus.
struct OrgField: View {
    let label: String
    @Binding var text: String
    var placeholder = ""
    var keyboard: UIKeyboardType = .default
    var capitalization: TextInputAutocapitalization = .never
    var multiline = false
    var enabled = true
    var hint: String? = nil
    var error: String? = nil
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Eyebrow(label, color: Rv.textMuted)
            Group {
                if multiline {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Rv.textDim), axis: .vertical)
                        .lineLimit(4...10)
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Rv.textDim))
                }
            }
            .rvStyle(RvType.body).foregroundStyle(Rv.text).tint(Rv.red)
            .keyboardType(keyboard).textInputAutocapitalization(capitalization).autocorrectionDisabled(!multiline)
            .focused($focused)
            .disabled(!enabled)
            .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
            .frame(maxWidth: .infinity, minHeight: multiline ? 108 : 52, alignment: multiline ? .topLeading : .leading)
            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.s)
                .stroke(error != nil ? Rv.red : (focused ? Rv.borderStrong : Rv.border)))
            .contentShape(Rectangle()).onTapGesture { focused = true }
            .opacity(enabled ? 1 : 0.5)
            .accessibilityLabel(label)
            if let error { Text(error).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
            else if let hint { Text(hint).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim) }
        }
    }
}

/// A date and time in the same field box, opening the system picker.
struct OrgDateField: View {
    let label: String
    @Binding var date: Date
    var enabled = true
    var hint: String? = "India time"

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Eyebrow(label, color: Rv.textMuted)
            HStack {
                Text(Fmt.dateBadge(date)).rvStyle(RvType.mono).foregroundStyle(Rv.text)
                Spacer(minLength: 0)
                Image(systemName: "calendar").font(.system(size: 16)).foregroundStyle(Rv.textDim)
            }
            .padding(.horizontal, RvSpace.l)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
            .overlay {
                // The real (invisible) picker sits on top so a tap opens the system date/time popover.
                DatePicker(label, selection: $date).labelsHidden().tint(Rv.red)
                    .colorMultiply(.clear).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .disabled(!enabled)
            }
            .opacity(enabled ? 1 : 0.5)
            if let hint { Text(hint).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim) }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Dialog

/// Android RvConfirmDialog: dark card over a scrim with a destructive confirm and a ghost dismiss.
struct OrgConfirmDialog: ViewModifier {
    let isPresented: Bool
    let title: String
    let message: String?
    let confirmTitle: String
    var dismissTitle = "Cancel"
    var destructive = true
    var loading = false
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.overlay {
            if isPresented {
                ZStack {
                    Rv.scrim.ignoresSafeArea().onTapGesture { if !loading { onDismiss() } }
                    VStack(alignment: .leading, spacing: RvSpace.m) {
                        Text(title).rvStyle(RvType.titleL).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
                        if let message { Text(message).rvStyle(RvType.body).foregroundStyle(Rv.textMuted) }
                        VStack(spacing: RvSpace.s) {
                            RvButton(confirmTitle, variant: destructive ? .destructive : .primary, loading: loading, height: 48, action: onConfirm)
                            RvButton(dismissTitle, variant: .ghost, enabled: !loading, height: 48, action: onDismiss)
                        }
                        .padding(.top, RvSpace.s)
                    }
                    .padding(RvSpace.xl)
                    .background(RoundedRectangle(cornerRadius: RvRadius.l).fill(Rv.surface2))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.l).stroke(Rv.border))
                    .padding(.horizontal, RvSpace.xl)
                    .accessibilityAddTraits(.isModal)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isPresented)
    }
}

extension View {
    func orgConfirmDialog(_ isPresented: Bool, title: String, message: String?, confirmTitle: String, dismissTitle: String = "Cancel",
                          destructive: Bool = true, loading: Bool = false,
                          onConfirm: @escaping () -> Void, onDismiss: @escaping () -> Void) -> some View {
        modifier(OrgConfirmDialog(isPresented: isPresented, title: title, message: message, confirmTitle: confirmTitle,
                                  dismissTitle: dismissTitle, destructive: destructive, loading: loading,
                                  onConfirm: onConfirm, onDismiss: onDismiss))
    }

    /// Pushed organizer screens draw their own RvTopBar.
    func orgScreen() -> some View {
        self.background(Rv.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: - Keypad

/// Amount keypad (Android AmountKeypad): 1–9, clear, 0, backspace; 64pt keys.
struct OrgAmountKeypad: View {
    let onDigit: (String) -> Void
    let onBackspace: () -> Void
    let onClear: () -> Void

    var body: some View {
        let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["C", "0", "⌫"]]
        VStack(spacing: RvSpace.s) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: RvSpace.s) {
                    ForEach(row, id: \.self) { key in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            switch key { case "C": onClear(); case "⌫": onBackspace(); default: onDigit(key) }
                        } label: {
                            Group {
                                if key == "⌫" { Image(systemName: "delete.left").font(.system(size: 20, weight: .semibold)) }
                                else { Text(key).rvStyle(key == "C" ? RvType.titleM : RvType.readoutM) }
                            }
                            .foregroundStyle(key == "C" ? Rv.textMuted : Rv.text)
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface))
                            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RvPressStyle(scale: 0.95))
                        .accessibilityLabel(key == "C" ? "Clear" : (key == "⌫" ? "Delete" : key))
                    }
                }
            }
        }
    }
}
