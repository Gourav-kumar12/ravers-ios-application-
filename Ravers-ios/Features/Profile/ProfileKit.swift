//
//  ProfileKit.swift
//  Profile-only building blocks, ported one to one from Android features/profile/ProfileComponents.kt.
//  Everything here is prefixed `Profile` so it can't clash with other features.
//

import SwiftUI

// MARK: - Avatar

/// "Milind Sharma" → "MS"; empty when there's no name.
func profileMonogram(_ name: String) -> String {
    name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
}

/// Round avatar: the primary photo when there is one, otherwise a monogram or a person glyph. Red ring.
struct ProfileAvatar: View {
    let name: String
    let photo: Data?
    var size: CGFloat = 88

    var body: some View {
        ZStack {
            Circle().fill(Rv.surface2)
            if let photo, let image = UIImage(data: photo) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if !profileMonogram(name).isEmpty {
                Text(profileMonogram(name)).rvStyle(size >= 72 ? RvType.displayM : RvType.displayS).foregroundStyle(Rv.text)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.3)).foregroundStyle(Rv.textDim)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Rv.red.opacity(0.7), lineWidth: 1.5))
        .accessibilityElement()
        .accessibilityLabel(photo != nil ? "Profile photo" : "Profile monogram")
    }
}

// MARK: - Menu card and rows

/// A grouped list surface (RvCard without padding); rows are separated with `ProfileMenuDivider`.
struct ProfileMenuCard<Content: View>: View {
    @ViewBuilder var content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        RvCard(padding: 0) { content }
    }
}

/// Hairline between menu rows, inset past the icon column unless `inset` is false.
struct ProfileMenuDivider: View {
    var inset = true
    var body: some View {
        RvDivider().padding(.leading, inset ? RvSpace.l + 24 + RvSpace.m : 0)
    }
}

/// Chevron glyph sized to match the Android 18dp Material chevron.
struct ProfileChevron: View {
    var symbol = "chevron.right"
    var body: some View {
        Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Rv.textDim)
            .frame(width: 18, height: 18)
    }
}

/// Tappable navigation row: icon, title, optional subtitle and a chevron (56pt+).
struct ProfileMenuRow: View {
    let symbol: String?
    let title: String
    var subtitle: String? = nil
    var tint: Color = Rv.text
    var iconTint: Color? = nil
    var trailing: String? = "chevron.right"
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: RvSpace.m) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 17, weight: .regular)).foregroundStyle(iconTint ?? tint)
                        .frame(width: 24)
                }
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text(title).rvStyle(RvType.titleS).foregroundStyle(tint)
                    if let subtitle { Text(subtitle).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let trailing { ProfileChevron(symbol: trailing) }
            }
            .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 1))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Expandable row (Privacy, Notifications, FAQs): optional icon, title, subtitle, rotating chevron.
struct ProfileDisclosure<Content: View>: View {
    var symbol: String? = nil
    let title: String
    var subtitle: String? = nil
    @Binding var isOpen: Bool
    @ViewBuilder var content: Content

    init(symbol: String? = nil, title: String, subtitle: String? = nil, isOpen: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.symbol = symbol; self.title = title; self.subtitle = subtitle; self._isOpen = isOpen; self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.24)) { isOpen.toggle() } } label: {
                HStack(spacing: RvSpace.m) {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(Rv.text).frame(width: 24)
                    }
                    VStack(alignment: .leading, spacing: RvSpace.xxs) {
                        Text(title).rvStyle(RvType.titleS).foregroundStyle(Rv.text).multilineTextAlignment(.leading)
                        if let subtitle { Text(subtitle).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Rv.textDim)
                        .frame(width: 20, height: 20)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(RvPressStyle(scale: 1))
            .accessibilityElement(children: .combine)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint(isOpen ? "Collapse" : "Expand")

            if isOpen {
                VStack(alignment: .leading, spacing: RvSpace.xs) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, RvSpace.l).padding(.bottom, RvSpace.l)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
    }
}

/// A whole-row switch (56pt+), disabled until settings have loaded.
struct ProfileToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var enabled = true

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                Text(title).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                Text(subtitle).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Rv.red)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .padding(.vertical, RvSpace.xs)
        .frame(minHeight: 56)
    }
}

// MARK: - Form pieces

/// Text field with a visible eyebrow label, dim placeholder and an optional hint or error line.
struct ProfileField: View {
    let label: String
    @Binding var text: String
    let placeholder: String
    var symbol: String? = nil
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
            HStack(alignment: multiline ? .top : .center, spacing: RvSpace.m) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Rv.textDim).frame(width: 18)
                }
                Group {
                    if multiline {
                        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Rv.textDim), axis: .vertical)
                            .lineLimit(4...8)
                    } else {
                        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Rv.textDim))
                    }
                }
                .rvStyle(RvType.body)
                .foregroundStyle(Rv.text)
                .tint(Rv.red)
                .keyboardType(keyboard)
                .textInputAutocapitalization(capitalization)
                .autocorrectionDisabled(!multiline)
                .focused($focused)
                .disabled(!enabled)
                .accessibilityLabel(label.capitalized)
            }
            .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
            .frame(minHeight: multiline ? 108 : 52, alignment: multiline ? .topLeading : .leading)
            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.s)
                .stroke(error != nil ? Rv.red : (focused ? Rv.borderStrong : Rv.border)))
            .animation(.easeOut(duration: 0.15), value: focused)
            .opacity(enabled ? 1 : 0.6)
            if let error {
                Text(error).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
            } else if let hint {
                Text(hint).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Selectable pill (Android SelectChip): 48pt tall, red when selected.
struct ProfileSelectChip: View {
    let text: String
    let selected: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text).rvStyle(RvType.label).foregroundStyle(selected ? Rv.onRed : Rv.text).lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .background(Capsule().fill(selected ? Rv.red : Rv.overlay))
                .overlay(Capsule().stroke(selected ? Rv.red : Rv.border))
                .frame(minHeight: RvSpace.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.95))
        .disabled(!enabled)
        .animation(.easeOut(duration: 0.15), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Wraps children onto multiple lines (Compose FlowRow).
struct ProfileFlowLayout: Layout {
    var spacing: CGFloat = RvSpace.s
    var lineSpacing: CGFloat = RvSpace.s

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 { x = 0; y += line + lineSpacing; line = 0 }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: maxWidth == .infinity ? widest : maxWidth, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += line + lineSpacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// "TO SEND" / "TO PUBLISH" list explaining a disabled primary button.
struct ProfileProblemList: View {
    let title: String
    let problems: [String]
    var body: some View {
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                Eyebrow(title, color: Rv.textDim)
                ForEach(problems, id: \.self) { problem in
                    HStack(alignment: .top, spacing: RvSpace.s) {
                        Rectangle().fill(Rv.red).frame(width: 8, height: 2).padding(.top, 8)
                        Text(problem).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Small red (or dim) status dot followed by an eyebrow.
struct ProfileStatusEyebrow: View {
    let text: String
    var dim = false
    var body: some View {
        HStack(spacing: RvSpace.s) {
            Circle().fill(dim ? Rv.textDim : Rv.red).frame(width: 6, height: 6)
            Eyebrow(text, color: Rv.redText)
        }
    }
}

// MARK: - Pushed-screen scaffold

/// Pushed profile screen: RvTopBar, then a scrolling column (gutter, 24pt between sections).
struct ProfileSubpage<Actions: View, Content: View>: View {
    let title: String
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    init(_ title: String, @ViewBuilder actions: () -> Actions = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title; self.actions = actions(); self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar(title, onBack: { dismiss() }) { actions }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: RvSpace.xl) { content }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, RvSpace.gutter)
                    .padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxl)
                    .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .clipped()
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Header card used at the top of Host a rave / Apply as a DJ.
struct ProfileIntroCard: View {
    var status: String? = nil
    var statusDim = false
    var eyebrow: String? = nil
    let title: String
    let message: String
    var body: some View {
        RvCard {
            if let status {
                ProfileStatusEyebrow(text: status, dim: statusDim).padding(.bottom, RvSpace.s)
            } else if let eyebrow {
                Eyebrow(eyebrow, color: Rv.red).padding(.bottom, RvSpace.s)
            }
            Text(title.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text)
            Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).padding(.top, RvSpace.xs)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Date patterns (Android Fmt.pattern)

/// Formats with a fixed pattern ("HH:mm", "EEE · HH:mm") in the en_IN locale, like Android.
func profileDatePattern(_ date: Date, _ pattern: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_IN")
    f.dateFormat = pattern
    return f.string(from: date)
}

// MARK: - Support email

enum ProfileSupport {
    static let email = "support@theravers.app"
    static let privacyURL = "https://theravers.app/privacy"
    static let noEmailApp = "No email app is set up on this phone. Write to \(email) from any email account."

    static func mailURL(subject: String, body: String = "") -> URL? {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = email
        c.queryItems = [URLQueryItem(name: "subject", value: subject)] + (body.isEmpty ? [] : [URLQueryItem(name: "body", value: body)])
        return c.url
    }

    /// Opens Mail addressed to support; calls `failed` when no mail app can take it.
    @MainActor
    static func open(subject: String, body: String = "", failed: @escaping () -> Void) {
        guard let url = mailURL(subject: subject, body: body) else { failed(); return }
        UIApplication.shared.open(url) { ok in if !ok { failed() } }
    }
}

/// `.alert` bound to an optional message.
extension View {
    func profileAlert(_ title: String, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
