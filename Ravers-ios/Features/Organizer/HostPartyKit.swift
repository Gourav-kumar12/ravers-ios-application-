import SwiftUI

// Pieces shared by Host a Party (organizers) and Organizer requests (super admins).

/// "SAT, 20 DEC · 9:00 PM – 2:00 AM (next day)".
func hostPartyWhen(_ start: Date?, _ end: Date?) -> String? {
    guard let start else { return nil }
    var text = Fmt.dateBadge(start)
    if let end {
        text += " – " + end.formatted(date: .omitted, time: .shortened).uppercased()
        if !Calendar.current.isDate(end, inSameDayAs: start) { text += " (NEXT DAY)" }
    }
    return text
}

/// "Pending" / "Approved" / "Rejected" / "Published" capsule.
struct HostStatusPill: View {
    let status: HostPartyStatus

    private var tint: Color {
        switch status {
        case .pending: Rv.warning
        case .approved: Rv.success
        case .rejected: Rv.redText
        case .published: Rv.text
        }
    }

    var body: some View {
        HStack(spacing: RvSpace.xs) {
            Circle().fill(status == .published ? Rv.red : tint).frame(width: 6, height: 6)
            Text(status.label.uppercased()).rvStyle(RvType.monoS).foregroundStyle(tint).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(status == .published ? Rv.red.opacity(0.18) : tint.opacity(0.12)))
        .overlay(Capsule().stroke(tint.opacity(0.3)))
        .accessibilityLabel("Status: \(status.label)")
    }
}

/// An icon and a line of detail ("mappin" · "Warehouse 7, Pune").
struct HostInfoLine: View {
    let symbol: String
    let text: String
    var color: Color = Rv.textMuted

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: RvSpace.s) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Rv.textDim).frame(width: 16)
            Text(text).rvStyle(RvType.bodyS).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// Ticket categories as rows: name, quantity, price.
struct HostTierTable: View {
    let tiers: [HostPartyTier]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(tiers.enumerated()), id: \.offset) { i, tier in
                if i > 0 { RvDivider() }
                HStack(spacing: RvSpace.m) {
                    Text(tier.name.isEmpty ? "Ticket \(i + 1)" : tier.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("× \(Fmt.number(tier.quantity))").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
                    Text(tier.price == 0 ? "FREE" : Fmt.rupees(tier.price)).rvStyle(RvType.price).foregroundStyle(Rv.text)
                        .frame(minWidth: 72, alignment: .trailing)
                }
                .padding(.vertical, RvSpace.s)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, RvSpace.m)
        .glassEffect(RvGlass.standard, in: RoundedRectangle(cornerRadius: RvRadius.s, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.hairline))
    }
}

/// Photos from the private `host-party-requests` bucket, through short-lived signed URLs. Tap to enlarge.
struct HostPhotoStrip: View {
    let paths: [String]
    var size = CGSize(width: 112, height: 140)
    @State private var urls: [String: URL] = [:]
    @State private var failed: Set<String> = []
    @State private var open: OpenPhoto?

    private struct OpenPhoto: Identifiable { let url: URL; var id: URL { url } }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: RvSpace.s) {
                ForEach(paths, id: \.self) { path in
                    Button { if let url = urls[path] { open = OpenPhoto(url: url) } } label: { thumb(path) }
                        .buttonStyle(RvPressStyle(scale: 0.97))
                        .disabled(urls[path] == nil)
                        .accessibilityLabel("Party photo")
                }
            }
        }
        .scrollIndicators(.hidden)
        .task(id: paths) {
            for path in paths where urls[path] == nil {
                if let url = await HostPartyService.signedURL(path) { urls[path] = url } else { failed.insert(path) }
            }
        }
        .sheet(item: $open) { photo in
            ZStack(alignment: .topTrailing) {
                Rv.background.ignoresSafeArea()
                AsyncImage(url: photo.url) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() } else { RvLoader() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                CircleIconButton("xmark", label: "Close") { open = nil }.padding(RvSpace.l)
            }
            .presentationBackground(Rv.background)
        }
    }

    private func thumb(_ path: String) -> some View {
        ZStack {
            Rv.surface2
            if let url = urls[path] {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else if phase.error != nil { Image(systemName: "photo").foregroundStyle(Rv.textDim) }
                    else { RvSkeleton(radius: 0) }
                }
            } else if failed.contains(path) {
                Image(systemName: "photo").foregroundStyle(Rv.textDim)
            } else {
                RvSkeleton(radius: 0)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: RvRadius.s))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.hairline))
    }
}

/// A date or a time in the app's field box; the (invisible) system picker sits on top and opens on tap.
struct HostPickerField: View {
    let label: String
    @Binding var date: Date
    let components: DatePickerComponents
    var range: PartialRangeFrom<Date>? = nil
    var enabled = true
    var hint: String? = nil

    private var text: String {
        components == .date
            ? profileDatePattern(date, "EEE, d MMM yyyy").uppercased()
            : date.formatted(date: .omitted, time: .shortened).uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Eyebrow(label, color: Rv.textMuted)
            HStack {
                Text(text).rvStyle(RvType.mono).foregroundStyle(Rv.text).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Image(systemName: components == .date ? "calendar" : "clock").font(.system(size: 15)).foregroundStyle(Rv.textDim)
            }
            .padding(.horizontal, RvSpace.l)
            .frame(maxWidth: .infinity, minHeight: 52)
            .glassEffect(RvGlass.standard, in: RoundedRectangle(cornerRadius: RvRadius.s, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
            .overlay {
                Group {
                    if let range {
                        DatePicker(label, selection: $date, in: range, displayedComponents: components)
                    } else {
                        DatePicker(label, selection: $date, displayedComponents: components)
                    }
                }
                .labelsHidden().tint(Rv.red)
                .colorMultiply(.clear).frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(!enabled)
            }
            .opacity(enabled ? 1 : 0.5)
            if let hint { Text(hint).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim) }
        }
        .accessibilityElement(children: .contain)
    }
}
