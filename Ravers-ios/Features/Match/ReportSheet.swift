import SwiftUI

/// Report reasons, matching `public.partner_reports.reason` (shared with Android).
enum ReportReason: String, CaseIterable, Identifiable {
    case fake, harassment, inappropriate, underage, spam, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fake: "Fake profile or scam"
        case .harassment: "Harassment or threats"
        case .inappropriate: "Inappropriate photos or messages"
        case .underage: "Looks under 18"
        case .spam: "Spam or selling"
        case .other: "Something else"
        }
    }
}

/// Report & block (Android ReportDialog): pick a reason, add optional details, send. The report goes
/// to the RAVERS.IN team for review; the person is blocked both ways and the match ends.
struct ReportSheet: View {
    let name: String
    let working: Bool
    let onDismiss: () -> Void
    let onSubmit: (_ reason: String, _ details: String?) -> Void

    @State private var reason: ReportReason?
    @State private var details = ""

    var body: some View {
        SocialDialog(title: "Report \(name)",
                     message: "Our team reviews every report. \(name) will be blocked and won't see you again.",
                     onDismiss: onDismiss) {
            ScrollView {
                VStack(spacing: RvSpace.xs) {
                    ForEach(ReportReason.allCases) { r in reasonRow(r) }
                    TextField("", text: $details,
                              prompt: Text("Add details (optional)").font(RvType.body.font).foregroundStyle(Rv.textDim),
                              axis: .vertical)
                        .lineLimit(2...5)
                        .font(RvType.body.font).foregroundStyle(Rv.text).tint(Rv.red)
                        .textInputAutocapitalization(.sentences)
                        .disabled(working)
                        .frame(minHeight: 48, alignment: .topLeading)
                        .padding(RvSpace.m)
                        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface2))
                        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
                        .padding(.top, RvSpace.xs)
                        .accessibilityLabel("Details, optional")
                        .onChange(of: details) { _, v in if v.count > 1000 { details = String(v.prefix(1000)) } }
                }
            }
            .frame(maxHeight: 360)
            .scrollBounceBehavior(.basedOnSize)
            RvButton("Report & block", variant: .destructive, enabled: reason != nil, loading: working, height: 48) {
                if let reason {
                    let d = details.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSubmit(reason.rawValue, d.isEmpty ? nil : d)
                }
            }
            RvButton("Cancel", variant: .ghost, enabled: !working, height: 48, action: onDismiss)
        }
    }

    private func reasonRow(_ r: ReportReason) -> some View {
        let selected = r == reason
        let shape = RoundedRectangle(cornerRadius: RvRadius.m)
        return Button { reason = r } label: {
            HStack(spacing: RvSpace.m) {
                ZStack {
                    Circle().stroke(selected ? Rv.red : Rv.textDim, lineWidth: 2)
                    Circle().fill(selected ? Rv.red : Rv.surface2).padding(4)
                }
                .frame(width: 18, height: 18)
                Text(r.label).rvStyle(RvType.body).foregroundStyle(Rv.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, RvSpace.m)
            .frame(minHeight: 48)
            .background(shape.fill(selected ? Rv.redTint : Rv.surface2))
            .overlay(shape.stroke(selected ? Rv.red : Rv.border))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(working)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityHint("Report reason")
    }
}
