//
//  CommunityKit.swift
//  Raverse-ios
//
//  Shared pieces for the Community screens, built from the Rv design kit (black canvas, red accent,
//  Liquid Glass controls).
//

import SwiftUI
import UIKit

// MARK: - Loading state

/// One list a screen shows: the items, whether the first load finished, and the last error.
@MainActor
@Observable
final class CommunityList<Item: Hashable> {
    private(set) var items: [Item] = []
    private(set) var loaded = false
    private(set) var error: String?
    private var running = false

    func load(_ fetch: () async throws -> [Item]) async {
        guard !running else { return }
        running = true
        defer { running = false }
        do {
            let fresh = try await fetch()
            guard !Task.isCancelled else { return }
            items = fresh
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = CommunityError.describe(error)
        }
        loaded = true
    }

    func replace(_ items: [Item]) { self.items = items }
}

// MARK: - Avatar

struct CommunityAvatar: View {
    let person: CommunityPerson
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Rv.redDeep, Rv.surface2], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(person.initial).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(Rv.text)
            if let url = person.avatarURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Rv.hairline))
        .accessibilityHidden(true)
    }
}

// MARK: - Header

/// Back arrow, a big title, the city under it, and trailing round buttons (matches the hub's sub-screens).
struct CommunityHeader<Actions: View>: View {
    let title: String
    var city: String?
    var onCity: (() -> Void)?
    let onBack: () -> Void
    @ViewBuilder var actions: Actions

    init(_ title: String, city: String? = nil, onCity: (() -> Void)? = nil, onBack: @escaping () -> Void,
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title; self.city = city; self.onCity = onCity; self.onBack = onBack; self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .center, spacing: RvSpace.s) {
            RvBackButton(action: onBack)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).rvStyle(RvType.displayM).foregroundStyle(Rv.text).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                if let onCity {
                    Button(action: onCity) {
                        HStack(spacing: 4) {
                            Image(systemName: "mappin").foregroundStyle(Rv.red)
                            Text(city ?? "All cities").foregroundStyle(Rv.textMuted)
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Rv.textDim)
                        }
                        .rvStyle(RvType.label)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("City, \(city ?? "All cities"). Change city")
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) { actions }
        }
        .padding(.top, RvSpace.s).padding(.bottom, RvSpace.m)
    }
}

// MARK: - Banner

/// The dimmed crowd photo banner at the top of each feature ("EXTRA TICKETS · Got an extra ticket?").
struct CommunityBanner: View {
    let eyebrow: String
    let title: String
    let message: String
    let symbol: String
    var image = "party-2"
    var onInfo: (() -> Void)? = nil

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear.frame(height: 190).frame(maxWidth: .infinity)
                .overlay { Image(image).resizable().scaledToFill() }
                .clipped()
                .grayscale(1).overlay(Color.black.opacity(0.62))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow(eyebrow, color: Rv.redText).tracking(2.5)
                HStack(alignment: .center, spacing: RvSpace.m) {
                    Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(Rv.text)
                        .frame(width: 48, height: 48)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.14)))
                    Text(title).rvStyle(RvType.displayM).foregroundStyle(Rv.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(RvSpace.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if let onInfo {
                CircleIconButton("info.circle", label: "How this works", size: 34, iconSize: 15, tint: Rv.redText, action: onInfo)
                    .padding(RvSpace.xs)
            }
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: RvRadius.l, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.l, style: .continuous).stroke(Rv.hairline))
    }
}

// MARK: - Pills

/// Outlined filter / sort pill. Selected is a red outline on a red tint.
struct CommunityPill: View {
    let title: String
    var symbol: String? = nil
    var selected = false
    var fill = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)) }
                Text(title).rvStyle(RvType.label).lineLimit(1)
                if fill { Spacer(minLength: 0) }
            }
            .foregroundStyle(selected ? Rv.redText : Rv.textMuted)
            .padding(.horizontal, 14).frame(minHeight: 40)
            .frame(maxWidth: fill ? .infinity : nil)
            .background(Capsule().fill(selected ? Rv.redTint : Color.clear))
            .overlay(Capsule().stroke(selected ? Rv.red.opacity(0.8) : Rv.border))
            .contentShape(Capsule())
        }
        .buttonStyle(RvPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Time

enum CommunityTime {
    /// "now", "34m ago", "11h ago", "3 days ago".
    static func ago(_ date: Date, now: Date = .now) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86_400 { return "\(s / 3600)h ago" }
        let d = s / 86_400
        return d == 1 ? "1 day ago" : "\(d) days ago"
    }

    private static let dayTime: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_IN"); f.dateFormat = "EEE d MMM · h:mm a"; return f
    }()
    static func dayAndTime(_ d: Date) -> String { dayTime.string(from: d) }

    private static let parts: (DateFormatter, DateFormatter, DateFormatter) = {
        let day = DateFormatter(); day.dateFormat = "d"
        let month = DateFormatter(); month.locale = Locale(identifier: "en_IN"); month.dateFormat = "MMM"
        let weekday = DateFormatter(); weekday.locale = Locale(identifier: "en_IN"); weekday.dateFormat = "EEE"
        return (day, month, weekday)
    }()
    static func day(_ d: Date) -> String { parts.0.string(from: d) }
    static func month(_ d: Date) -> String { parts.1.string(from: d).uppercased() }
    static func weekday(_ d: Date) -> String { parts.2.string(from: d).uppercased() }
}

// MARK: - Party picker

/// Upcoming parties for the "which party?" field in the forms.
@MainActor
@Observable
final class UpcomingParties {
    static let shared = UpcomingParties()
    private(set) var events: [Event] = []

    func load() async {
        if events.isEmpty, let cached = PartyRepository.cached() { events = upcoming(cached.events) }
        if let fresh = try? await PartyRepository.fetch() { events = upcoming(fresh.events) }
    }
    private func upcoming(_ list: [Event]) -> [Event] { list.filter { $0.date.addingTimeInterval(8 * 3600) > .now } }
}

struct PartyPickerField: View {
    @Binding var selection: Event?
    var city: String?
    @State private var open = false
    private var parties: UpcomingParties { UpcomingParties.shared }

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: RvSpace.m) {
                Image(systemName: "music.note.house.fill").foregroundStyle(Rv.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(selection?.name ?? "Choose a party").rvStyle(RvType.titleS)
                        .foregroundStyle(selection == nil ? Rv.textDim : Rv.text).lineLimit(1)
                    if let selection {
                        Text("\(selection.venue), \(selection.city) · \(CommunityTime.dayAndTime(selection.date))")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Rv.textDim)
            }
            .padding(RvSpace.l)
            .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selection.map { "Party, \($0.name). Change" } ?? "Choose a party")
        .task { await parties.load() }
        .sheet(isPresented: $open) {
            NavigationStack {
                List {
                    let list = sorted
                    if list.isEmpty {
                        Text("No upcoming parties yet.").foregroundStyle(Rv.textMuted)
                    }
                    ForEach(list) { event in
                        Button {
                            selection = event
                            open = false
                        } label: {
                            HStack(spacing: RvSpace.m) {
                                PartyPoster(imageName: event.imageName).frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.name).font(.headline).foregroundStyle(Rv.text).lineLimit(1)
                                    Text("\(event.venue), \(event.city) · \(CommunityTime.dayAndTime(event.date))")
                                        .font(.footnote).foregroundStyle(Rv.textMuted).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if selection?.id == event.id { Image(systemName: "checkmark").foregroundStyle(Rv.red) }
                            }
                        }
                        .listRowBackground(Rv.surface)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Rv.background)
                .navigationTitle("Which party?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { open = false } } }
            }
            .presentationDetents([.medium, .large])
            .environment(\.colorScheme, .dark)
        }
    }

    /// Parties in the picked city first, then the rest, soonest first.
    private var sorted: [Event] {
        guard let city else { return parties.events }
        let here = parties.events.filter { CityCatalog.matches($0.city, city) }
        return here + parties.events.filter { !CityCatalog.matches($0.city, city) }
    }
}

// MARK: - Form pieces

struct CommunityField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    var limit: Int = 80
    var axis: Axis = .horizontal
    var keyboard: UIKeyboardType = .default

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.xs) {
            Eyebrow(title)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Rv.textDim), axis: axis)
                .lineLimit(axis == .vertical ? 3...6 : 1...1)
                .keyboardType(keyboard)
                .font(RvType.body.font).foregroundStyle(Rv.text).tint(Rv.red)
                .padding(RvSpace.m).frame(minHeight: RvSpace.touch)
                .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(text.count > limit ? Rv.red : Rv.border))
                .onChange(of: text) { _, new in if new.count > limit + 20 { text = String(new.prefix(limit + 20)) } }
                .accessibilityLabel(title)
            if text.count > limit {
                Text("\(text.count) / \(limit)").rvStyle(RvType.monoS).foregroundStyle(Rv.redText)
            }
        }
    }
}

struct CommunityStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit: (Int) -> String = { "\($0)" }

    var body: some View {
        HStack {
            Eyebrow(title)
            Spacer()
            CircleIconButton("minus", label: "Fewer", size: 34, iconSize: 14) { if value > range.lowerBound { value -= 1 } }
                .disabled(value <= range.lowerBound).opacity(value <= range.lowerBound ? 0.4 : 1)
            Text(unit(value)).rvStyle(RvType.titleM).foregroundStyle(Rv.text).monospacedDigit()
                .frame(minWidth: 72)
            CircleIconButton("plus", label: "More", size: 34, iconSize: 14) { if value < range.upperBound { value += 1 } }
                .disabled(value >= range.upperBound).opacity(value >= range.upperBound ? 0.4 : 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(unit(value))
        .accessibilityAdjustableAction { dir in
            if dir == .increment, value < range.upperBound { value += 1 }
            if dir == .decrement, value > range.lowerBound { value -= 1 }
        }
    }
}

/// A sheet's frame: title row with close, scrolling content, and a bottom action.
struct CommunitySheet<Content: View>: View {
    let title: String
    let action: String
    var busy = false
    var canSubmit = true
    var error: String?
    let onClose: () -> Void
    let onSubmit: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).rvStyle(RvType.displayS).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
                Spacer()
                CircleIconButton("xmark", label: "Close", size: 34, iconSize: 14, action: onClose)
            }
            .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.l).padding(.bottom, RvSpace.s)
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.l) { content }
                    .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.s)
            }
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: RvSpace.s) {
                if let error { Text(error).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText).multilineTextAlignment(.center) }
                RvButton(action, enabled: canSubmit, loading: busy, action: onSubmit)
            }
            .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.m)
        }
        .background(Rv.surface.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Rv.surface)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Post composer

/// Write a discussion comment, a Buzz post or a Lost & Found note.
struct PostComposer: View {
    let kind: PostKind
    var partyID: String? = nil
    var city: String? = nil
    var categories: [PostCategory] = []
    var allowsLostFound = false
    let onPosted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var category: PostCategory = .general
    @State private var lostFound: PostKind = .lost
    @State private var busy = false
    @State private var error: String?
    @State private var id = UUID()

    private var title: String {
        switch kind {
        case .discussion: "Comment"
        case .buzz: "Post to Buzz"
        case .lost, .found: "Lost & Found"
        }
    }

    var body: some View {
        CommunitySheet(title: title, action: "POST", busy: busy,
                       canSubmit: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 1000,
                       error: error, onClose: { dismiss() }, onSubmit: submit) {
            if allowsLostFound {
                HStack(spacing: RvSpace.s) {
                    CommunityPill(title: "I lost something", symbol: "questionmark.circle", selected: lostFound == .lost, fill: true) { lostFound = .lost }
                    CommunityPill(title: "I found something", symbol: "hand.raised", selected: lostFound == .found, fill: true) { lostFound = .found }
                }
            }
            if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: RvSpace.s) {
                        ForEach(categories) { c in CommunityPill(title: c.label, selected: category == c) { category = c } }
                    }
                }
            }
            CommunityField(title: "Your post", text: $text, prompt: placeholder, limit: 1000, axis: .vertical)
            Text("Be kind. Don't share phone numbers or payment details in public posts.")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
        }
        .onChange(of: text) { _, _ in if !busy { id = UUID() } }
    }

    private var placeholder: String {
        switch kind {
        case .discussion: "Ask about entry, parking, the lineup…"
        case .buzz: "What's the buzz tonight?"
        case .lost, .found: "What, where and when — e.g. black jacket near the bar, Saturday 2 AM"
        }
    }

    private func submit() {
        busy = true
        error = nil
        let finalKind = allowsLostFound ? lostFound : kind
        Task {
            do {
                try await CommunityService.post(id: id, kind: finalKind, party: partyID, city: city,
                                                category: categories.isEmpty ? .general : category, body: text)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onPosted()
                dismiss()
            } catch {
                self.error = CommunityError.describe(error)
            }
            busy = false
        }
    }
}

// MARK: - Post card

struct PostCard: View {
    let post: CommunityPost
    var showParty = false
    let onLike: () -> Void
    let onDelete: () -> Void
    let onReport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack(spacing: RvSpace.s) {
                CommunityAvatar(person: post.author, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(post.author.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(CommunityTime.ago(post.createdAt))
                        if post.kind == "lost" { Text("· LOST").foregroundStyle(Rv.warning) }
                        if post.kind == "found" { Text("· FOUND").foregroundStyle(Rv.success) }
                        if post.kind == "discussion", post.category != "general" {
                            Text("· \(post.category.uppercased())").foregroundStyle(Rv.redText)
                        }
                    }
                    .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                }
                Spacer(minLength: 0)
                Menu {
                    if post.isMine {
                        Button("Delete post", systemImage: "trash", role: .destructive, action: onDelete)
                    } else {
                        Button("Report and block \(post.author.name)", systemImage: "flag", role: .destructive, action: onReport)
                    }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Rv.textDim).frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("More for this post")
            }
            Text(post.body).rvStyle(RvType.body).foregroundStyle(Rv.text).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                if showParty, let party = post.partyName {
                    Label(party, systemImage: "music.note").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: onLike) {
                    HStack(spacing: 4) {
                        Image(systemName: post.liked ? "heart.fill" : "heart")
                        if post.likes > 0 { Text("\(post.likes)").monospacedDigit() }
                    }
                    .rvStyle(RvType.label).foregroundStyle(post.liked ? Rv.red : Rv.textMuted)
                    .frame(minWidth: 44, minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(post.liked ? "Unlike, \(post.likes) likes" : "Like, \(post.likes) likes")
            }
        }
        .padding(RvSpace.l)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
    }
}

/// Like / delete / report for a post list, updating the list at once.
@MainActor
enum PostActions {
    static func like(_ post: CommunityPost, in list: CommunityList<CommunityPost>) {
        var items = list.items
        if let i = items.firstIndex(where: { $0.id == post.id }) {
            items[i].liked.toggle()
            items[i].likes += items[i].liked ? 1 : -1
            list.replace(items)
        }
        UISelectionFeedbackGenerator().selectionChanged()
        Task { _ = try? await CommunityService.toggleLike(post.id) }
    }

    static func delete(_ post: CommunityPost, in list: CommunityList<CommunityPost>) {
        list.replace(list.items.filter { $0.id != post.id })
        Task { try? await CommunityService.deletePost(post.id) }
    }

    static func report(_ person: CommunityPerson, in list: CommunityList<CommunityPost>) {
        list.replace(list.items.filter { $0.author.id != person.id })
        Task { try? await CommunityService.report(person.id, reason: "inappropriate") }
    }
}

// MARK: - Empty / error

struct CommunityListState: View {
    let loaded: Bool
    let isEmpty: Bool
    let error: String?
    let emptySymbol: String
    let emptyTitle: String
    let emptyMessage: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    let onRetry: () -> Void

    var body: some View {
        if !loaded {
            RvLoader().frame(maxWidth: .infinity).padding(.vertical, RvSpace.xxl)
        } else if let error, isEmpty {
            RvErrorState(message: error, title: "Couldn't load", onRetry: onRetry)
        } else if isEmpty {
            RvEmptyState(symbol: emptySymbol, title: emptyTitle, message: emptyMessage, actionTitle: actionTitle, onAction: onAction)
        }
    }
}
