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

/// Report & block: pick a reason, add optional details, send. The report goes to the RAVERS.IN
/// team for review; the person is blocked both ways and the match ends.
struct ReportSheet: View {
    let name: String
    /// Returns true when the report reached the server.
    let onSubmit: (_ reason: String, _ details: String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var reason: ReportReason?
    @State private var details = ""
    @State private var working = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Our team reviews every report. \(name) will be blocked and won't see you again.")
                        .font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
                }
                Section("Reason") {
                    Picker("Reason", selection: $reason) {
                        ForEach(ReportReason.allCases) { r in
                            Text(r.label).tag(Optional(r))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section("Details (optional)") {
                    TextField("What happened?", text: $details, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: details) { _, v in if v.count > 1000 { details = String(v.prefix(1000)) } }
                }
                if failed {
                    Section {
                        Text("Couldn't send your report. Check your connection and try again.")
                            .foregroundStyle(Color.rvRed)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.rvBackground)
            .navigationTitle("Report \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Report & block", role: .destructive) {
                            guard let reason else { return }
                            working = true
                            failed = false
                            Task {
                                let ok = await onSubmit(reason.rawValue, details)
                                working = false
                                failed = !ok
                            }
                        }
                        .disabled(reason == nil)
                    }
                }
            }
            .interactiveDismissDisabled(working)
        }
    }
}
