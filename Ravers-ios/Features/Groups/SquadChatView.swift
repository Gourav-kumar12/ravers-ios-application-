//
//  SquadChatView.swift
//  An Offline Group's chat: text, photos from the library, stickers and locations. The bar under the title
//  shows whether it's going online or phone to phone, and switches by itself.
//

import CoreLocation
import MapKit
import PhotosUI
import Supabase
import SwiftUI

struct SquadChatView: View {
    let groupID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(SquadStore.self) private var store
    @State private var live = CommunityLive()
    @State private var draft = ""
    @State private var showAttach = false
    @State private var showStickers = false
    @State private var showMembers = false
    @State private var showMap = false
    @State private var focusOn: SquadMessage?
    @State private var viewing: SquadMessage?
    @State private var picked: PhotosPickerItem?
    @State private var showPicker = false
    @State private var locating = false
    @State private var confirmLocation = false
    @State private var problem: String?
    @State private var locator = SquadLocator()

    private var squad: Squad? { store.squad(groupID) }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar(squad?.name ?? "Group", onBack: { dismiss() }) {
                if !store.latestLocations(groupID).isEmpty {
                    CircleIconButton("map", label: "Group map") { focusOn = nil; showMap = true }
                }
                CircleIconButton("person.2", label: "Members and invite code") { showMembers = true }
            }
            SquadLinkBar(link: store.link(for: groupID))
                .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
            if let problem {
                RvBanner(message: problem, symbol: "exclamationmark.circle", actionTitle: "OK") { self.problem = nil }
                    .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
            }
            if squad == nil {
                RvEmptyState(symbol: "lock", title: "Group not found", message: "You're not in this group any more.")
                    .frame(maxHeight: .infinity)
            } else {
                thread
            }
        }
        .frame(maxWidth: 560).frame(maxWidth: .infinity)
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task {
            await store.refresh(group: groupID)
            live.start("squad", tables: [.init(name: "community_group_messages", filter: .eq("group_id", value: groupID))],
                       poll: .seconds(30)) { await store.refresh(group: groupID) }
        }
        .onDisappear { live.stop() }
        .photosPicker(isPresented: $showPicker, selection: $picked, matching: .images, photoLibrary: .shared())
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    problem = "Couldn't open that photo."; return
                }
                if !store.send(.photo(data, caption: ""), to: groupID) { problem = "That photo couldn't be prepared." }
            }
        }
        .sheet(isPresented: $showStickers) {
            SquadStickerPicker { id in
                showStickers = false
                store.send(.sticker(id), to: groupID)
            }
        }
        .sheet(isPresented: $showMembers) { if let squad { SquadMembersSheet(squad: squad) { dismiss() } } }
        .sheet(item: $viewing) { m in SquadPhotoViewer(message: m) }
        .fullScreenCover(isPresented: $showMap) { SquadMapView(groupID: groupID, focus: focusOn) }
        .confirmationDialog("Share your location?", isPresented: $confirmLocation, titleVisibility: .visible) {
            Button("Share my current location") { shareLocation() }
        } message: {
            Text("Everyone in \(squad?.name ?? "this group") will see where you are now. It's a one-time pin, not live tracking.")
        }
    }

    // MARK: Thread

    private var thread: some View {
        let items = store.thread(groupID)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: RvSpace.s) {
                    if items.isEmpty {
                        RvEmptyState(symbol: "bubble.left.and.bubble.right", title: "Say hi",
                                     message: "Agree a meeting spot now. If the signal drops, this chat keeps going phone to phone.")
                    }
                    ForEach(items) { m in
                        SquadBubble(message: m, isMine: store.isMine(m), showSender: !store.isMine(m),
                                    onPhoto: { viewing = m }, onLocation: { focusOn = m; showMap = true })
                            .id(m.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.s)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: items.count) { withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) } }
            .refreshable { await store.refresh(group: groupID) }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        }
    }

    // MARK: Composer

    private var composer: some View {
        let canSend = SquadText.clean(draft, max: 2000) != nil && draft.count <= 2000
        return VStack(spacing: RvSpace.s) {
            if showAttach {
                HStack(spacing: RvSpace.s) {
                    attach("Photo", "photo.on.rectangle") { showPicker = true }
                    attach("Sticker", "face.smiling") { showStickers = true }
                    attach(locating ? "Finding you…" : "Location", "location.fill") { confirmLocation = true }
                        .disabled(locating)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(alignment: .bottom, spacing: RvSpace.s) {
                Button { withAnimation(.snappy) { showAttach.toggle() } } label: {
                    Image(systemName: "plus").font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Rv.text)
                        .rotationEffect(.degrees(showAttach ? 45 : 0))
                        .frame(width: RvSpace.touch, height: RvSpace.touch)
                        .glassEffect(RvGlass.standard, in: Circle())
                }
                .buttonStyle(RvGlassPressStyle())
                .accessibilityLabel(showAttach ? "Hide attachments" : "Add photo, sticker or location")
                TextField("", text: $draft, prompt: Text("Message the group…").foregroundStyle(Rv.textDim), axis: .vertical)
                    .lineLimit(1...5)
                    .font(RvType.body.font).foregroundStyle(Rv.text).tint(Rv.red)
                    .padding(RvSpace.m).frame(minHeight: RvSpace.touch)
                    .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
                    .accessibilityLabel("Message")
                Button {
                    if store.send(.text(draft), to: groupID) { draft = "" }
                } label: {
                    Image(systemName: "paperplane.fill").font(.system(size: 18))
                        .foregroundStyle(canSend ? Rv.onRed : Rv.textDim)
                        .frame(width: RvSpace.touch, height: RvSpace.touch)
                        .glassEffect(canSend ? RvGlass.primary : RvGlass.standard, in: Circle())
                }
                .buttonStyle(RvGlassPressStyle())
                .disabled(!canSend)
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, RvSpace.gutter - RvSpace.xs).padding(.vertical, RvSpace.s)
        .background(Rv.glass)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(Rv.border).frame(height: 1) }
        .environment(\.colorScheme, .dark)
    }

    private func attach(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy) { showAttach = false }
            action()
        } label: {
            Label(title, systemImage: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Rv.text)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .glassEffect(RvGlass.standard, in: Capsule())
        }
        .buttonStyle(RvGlassPressStyle())
    }

    private func shareLocation() {
        locating = true
        Task {
            defer { locating = false }
            do {
                let fix = try await locator.current()
                let label = fix.horizontalAccuracy > 0 ? "within \(Int(fix.horizontalAccuracy.rounded())) m" : ""
                store.send(.location(lat: fix.coordinate.latitude, lng: fix.coordinate.longitude, label: label), to: groupID)
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? "Couldn't find your location."
            }
        }
    }
}

// MARK: - Link bar

/// "Online" or "Offline mode", with how messages travel right now.
struct SquadLinkBar: View {
    let link: SquadLink

    private var color: Color {
        switch link {
        case .online: Rv.success
        case .offlineNearby: Color(hex: 0xC27A00)
        case .offlineAlone: Rv.textDim
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: RvSpace.s) {
            ZStack {
                Circle().fill(color.opacity(0.25)).frame(width: 16, height: 16)
                Circle().fill(color).frame(width: 8, height: 8)
            }
            .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Image(systemName: link.isOnline ? "wifi" : "dot.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .bold))
                    Text(link.title.uppercased()).rvStyle(RvType.monoS)
                }
                .foregroundStyle(color)
                Text(link.detail).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RvSpace.m).padding(.vertical, RvSpace.s)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color.opacity(0.08)))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(color.opacity(0.3)))
        .animation(.smooth, value: link)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(link.title). \(link.detail)")
    }
}

// MARK: - Bubbles

struct SquadBubble: View {
    let message: SquadMessage
    let isMine: Bool
    let showSender: Bool
    let onPhoto: () -> Void
    let onLocation: () -> Void
    @Environment(SquadStore.self) private var store

    private var footer: String {
        let time = SocialTime.time(message.sentAt)
        guard isMine else { return message.delivery == .nearby ? "\(time) · via nearby" : time }
        switch message.delivery {
        case .server: return "\(time) · Sent"
        case .nearby: return "\(time) · Sent nearby"
        case .waiting: return "\(time) · Waiting for signal"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if isMine { Spacer(minLength: RvSpace.xxxl) }
            VStack(alignment: isMine ? .trailing : .leading, spacing: RvSpace.xs) {
                if showSender {
                    Text(message.senderName.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.redText).lineLimit(1)
                }
                content
                HStack(spacing: 4) {
                    if isMine && message.delivery == .waiting { Image(systemName: "clock").font(.system(size: 10, weight: .bold)) }
                    if message.delivery == .nearby { Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 10, weight: .bold)) }
                    Text(footer).rvStyle(RvType.monoS)
                }
                .foregroundStyle(Rv.textDim)
            }
            .frame(maxWidth: 300, alignment: isMine ? .trailing : .leading)
            if !isMine { Spacer(minLength: RvSpace.xxxl) }
        }
        .opacity(isMine && message.delivery == .waiting ? 0.8 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(isMine ? "You" : message.senderName): \(message.preview), \(footer)")
    }

    @ViewBuilder private var content: some View {
        switch message.kind {
        case .text:
            let r = RvRadius.m, tail = RvRadius.xs
            let shape = UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: isMine ? r : tail,
                                               bottomTrailingRadius: isMine ? tail : r, topTrailingRadius: r)
            Text(message.body).rvStyle(RvType.body).foregroundStyle(isMine ? Rv.onRed : Rv.text)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, RvSpace.m).padding(.vertical, RvSpace.s + RvSpace.xxs)
                .background(shape.fill(isMine ? Rv.red : Rv.surface2))
        case .sticker:
            let s = SquadSticker.find(message.sticker)
            VStack(spacing: 2) {
                Text(s?.emoji ?? "✨").font(.system(size: 64))
                Text(s?.caption ?? "STICKER").font(.system(size: 12, weight: .heavy)).tracking(1)
                    .foregroundStyle(Rv.onRed)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Rv.redCTA))
                    .rotationEffect(.degrees(isMine ? 3 : -3))
            }
            .padding(.vertical, RvSpace.xs)
        case .image:
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                SquadPhotoThumb(message: message).onTapGesture(perform: onPhoto)
                if !message.body.isEmpty {
                    Text(message.body).rvStyle(RvType.bodyS).foregroundStyle(Rv.text)
                }
            }
        case .location:
            Button(action: onLocation) {
                VStack(alignment: .leading, spacing: 0) {
                    if let c = message.coordinate {
                        Map(initialPosition: .region(MKCoordinateRegion(center: c, latitudinalMeters: 300, longitudinalMeters: 300)),
                            interactionModes: []) {
                            Marker(message.senderName, systemImage: "figure.dance", coordinate: c).tint(Rv.red)
                        }
                        .frame(width: 230, height: 130)
                        .allowsHitTesting(false)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "location.fill").foregroundStyle(Rv.red)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(isMine ? "My location" : "\(message.senderName)'s location").rvStyle(RvType.titleS)
                                .foregroundStyle(Rv.text)
                            Text(message.body.isEmpty ? "Tap to see on the map" : message.body)
                                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Rv.textDim)
                    }
                    .padding(RvSpace.s)
                }
                .frame(width: 230)
                .background(Rv.surface0)
                .clipShape(RoundedRectangle(cornerRadius: RvRadius.m, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.m, style: .continuous).stroke(Rv.border))
            }
            .buttonStyle(RvPressStyle())
        }
    }
}

struct SquadPhotoThumb: View {
    let message: SquadMessage
    var maxSide: CGFloat = 230
    @Environment(SquadStore.self) private var store
    @State private var image: UIImage?
    @State private var tried = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rv.surface2
                VStack(spacing: 6) {
                    if tried {
                        Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(Rv.textDim)
                        Text("Photo loads with signal").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    } else {
                        RvLoader(height: 18)
                    }
                }
            }
        }
        .frame(width: maxSide, height: maxSide * 0.75)
        .clipShape(RoundedRectangle(cornerRadius: RvRadius.m, style: .continuous))
        .contentShape(Rectangle())
        .task(id: "\(message.id)-\(store.isOnline)") {
            if image == nil { image = await store.photo(for: message) }
            tried = true
        }
        .accessibilityLabel("Photo")
    }
}

struct SquadPhotoViewer: View {
    let message: SquadMessage
    @Environment(\.dismiss) private var dismiss
    @Environment(SquadStore.self) private var store
    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .scaleEffect(zoom)
                    .gesture(MagnifyGesture().onChanged { zoom = max(1, min(4, $0.magnification)) }
                        .onEnded { _ in withAnimation(.snappy) { zoom = 1 } })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RvLoader(color: .white).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if let image {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Photo", image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
            }
            .padding()
        }
        .task { image = await store.photo(for: message) }
    }
}

// MARK: - Stickers

struct SquadStickerPicker: View {
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            Text("Stickers").rvStyle(RvType.displayS).foregroundStyle(Rv.text).padding(.top, RvSpace.xl)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: RvSpace.m), count: 4), spacing: RvSpace.m) {
                    ForEach(SquadSticker.all) { s in
                        Button { pick(s.id) } label: {
                            VStack(spacing: 4) {
                                Text(s.emoji).font(.system(size: 40))
                                Text(s.caption).font(.system(size: 9, weight: .heavy)).tracking(0.5)
                                    .foregroundStyle(Rv.redText).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity, minHeight: 84)
                            .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
                        }
                        .buttonStyle(RvPressStyle())
                        .accessibilityLabel(s.caption.capitalized)
                    }
                }
            }
        }
        .padding(.horizontal, RvSpace.gutter)
        .background(Rv.background.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Members

struct SquadMembersSheet: View {
    let squad: Squad
    let onLeft: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SquadStore.self) private var store
    @State private var confirmLeave = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                if let code = squad.inviteCode {
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("INVITE CODE").font(.caption.weight(.semibold)).foregroundStyle(Rv.textDim)
                                Text(code).font(.system(size: 28, weight: .bold, design: .monospaced)).foregroundStyle(Rv.text)
                            }
                            Spacer()
                            Button(copied ? "Copied" : "Copy") { UIPasteboard.general.string = code; copied = true }
                                .buttonStyle(.bordered)
                            ShareLink(item: "Join my group \"\(squad.name)\" on RAVERS.IN: Partner > Offline Groups > Join with a code > \(code)") {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                        }
                        .listRowBackground(Rv.surface)
                    } footer: {
                        Text("Share it before you go. Joining needs internet once; after that the group works offline too.")
                    }
                }
                Section("\(squad.members.count) of 30") {
                    let near = store.mesh.membersInRange(squad.id)
                    ForEach(squad.members) { m in
                        HStack(spacing: RvSpace.m) {
                            CommunityAvatar(person: CommunityPerson(id: m.id, name: m.name, avatarPath: m.avatarPath), size: 34)
                            Text(m.id == store.userID ? "\(m.name) (you)" : m.name).foregroundStyle(Rv.text)
                            Spacer()
                            if near.contains(m.id) {
                                Label("Nearby", systemImage: "dot.radiowaves.left.and.right").font(.footnote).foregroundStyle(Rv.success)
                            } else if m.role == "owner" {
                                Text("Started it").font(.footnote).foregroundStyle(Rv.textDim)
                            }
                        }
                        .listRowBackground(Rv.surface)
                    }
                }
                Section {
                    Button("Leave group", role: .destructive) { confirmLeave = true }.listRowBackground(Rv.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Rv.background)
            .navigationTitle(squad.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Leave \(squad.name)?", isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("Leave", role: .destructive) {
                    Task {
                        try? await store.leave(squad.id)
                        dismiss()
                        onLeft()
                    }
                }
            } message: {
                Text("You'll stop getting its messages. You can rejoin with the invite code. Leaving needs internet.")
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Map

/// Everyone's latest shared location in a group. Pins and distances work offline; map tiles need internet
/// (or ones already cached).
struct SquadMapView: View {
    let groupID: String
    var focus: SquadMessage?
    @Environment(\.dismiss) private var dismiss
    @Environment(SquadStore.self) private var store
    @State private var position: MapCameraPosition = .automatic
    @State private var locator = SquadLocator()
    @State private var sharing = false
    @State private var problem: String?

    var body: some View {
        let pins = store.latestLocations(groupID)
        ZStack(alignment: .top) {
            Map(position: $position) {
                UserAnnotation()
                ForEach(pins) { m in
                    if let c = m.coordinate {
                        Annotation(store.isMine(m) ? "You" : m.senderName, coordinate: c) {
                            Text(String((store.isMine(m) ? "You" : m.senderName).prefix(1)).uppercased())
                                .font(.system(size: 15, weight: .bold)).foregroundStyle(Rv.onRed)
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(Rv.red))
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                        }
                    }
                }
            }
            .mapControls { MapUserLocationButton(); MapCompass() }
            .ignoresSafeArea()

            HStack {
                CircleIconButton("xmark", label: "Close") { dismiss() }
                Spacer()
            }
            .padding(.horizontal, RvSpace.m)
        }
        .safeAreaInset(edge: .bottom) { sheet(pins) }
        .onAppear {
            if let c = focus?.coordinate {
                position = .region(MKCoordinateRegion(center: c, latitudinalMeters: 400, longitudinalMeters: 400))
            }
        }
    }

    private func sheet(_ pins: [SquadMessage]) -> some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            SquadLinkBar(link: store.link(for: groupID))
            if let problem { Text(problem).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
            ForEach(pins.prefix(4)) { m in
                HStack(spacing: RvSpace.s) {
                    Image(systemName: "mappin.circle.fill").foregroundStyle(Rv.red)
                    Text(store.isMine(m) ? "You" : m.senderName).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                    Text("· \(CommunityTime.ago(m.sentAt))\(distance(m).map { " · \($0)" } ?? "")")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                    Spacer(minLength: 0)
                    if !store.isMine(m), let c = m.coordinate {
                        Button("Go") {
                            let item = MKMapItem(location: CLLocation(latitude: c.latitude, longitude: c.longitude), address: nil)
                            item.name = m.senderName
                            item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                        }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Rv.redText)
                        .accessibilityLabel("Walking directions to \(m.senderName)")
                    }
                }
                .onTapGesture {
                    if let c = m.coordinate {
                        withAnimation { position = .region(MKCoordinateRegion(center: c, latitudinalMeters: 300, longitudinalMeters: 300)) }
                    }
                }
            }
            RvButton(sharing ? "Finding you…" : "Share my location", loading: sharing, symbol: "location.fill", height: 48) {
                share()
            }
        }
        .padding(RvSpace.l)
        .background(RoundedRectangle(cornerRadius: RvRadius.l, style: .continuous).fill(Rv.surface))
        .padding(.horizontal, RvSpace.m)
        .environment(\.colorScheme, .dark)
    }

    private func distance(_ m: SquadMessage) -> String? {
        guard !store.isMine(m), let mine = locator.last, let c = m.coordinate else { return nil }
        let d = mine.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        return d < 1000 ? "\(Int(d.rounded())) m away" : String(format: "%.1f km away", d / 1000)
    }

    private func share() {
        sharing = true
        problem = nil
        Task {
            defer { sharing = false }
            do {
                let fix = try await locator.current()
                store.send(.location(lat: fix.coordinate.latitude, lng: fix.coordinate.longitude,
                                     label: "within \(Int(max(fix.horizontalAccuracy, 0).rounded())) m"), to: groupID)
                withAnimation { position = .region(MKCoordinateRegion(center: fix.coordinate, latitudinalMeters: 400, longitudinalMeters: 400)) }
            } catch {
                problem = (error as? LocalizedError)?.errorDescription
            }
        }
    }
}
