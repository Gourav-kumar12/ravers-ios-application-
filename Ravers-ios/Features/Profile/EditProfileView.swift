import SwiftUI
import PhotosUI

/// Edit profile (Android EditProfileView.kt). Edits a local draft; nothing is written until SAVE.
struct EditProfileView: View {
    let model: ProfileViewModel

    @Environment(\.dismiss) private var dismiss
    /// Never start from a blank profile: saving one would wipe the server copy.
    @State private var draft: UserProfile?
    @State private var primaryPicker: PhotosPickerItem?
    @State private var secondaryPicker: PhotosPickerItem?
    @State private var saving = false
    @State private var saveError: String?
    @State private var photoError: String?

    init(model: ProfileViewModel) {
        self.model = model
        _draft = State(initialValue: model.profile)
    }

    private var isSaving: Bool { saving || model.isSaving }

    var body: some View {
        ProfileSubpage("Edit profile") {
            TextAction("SAVE", enabled: draft != nil && !isSaving) { save() }
        } content: {
            if let binding = Binding($draft) {
                form(binding)
            } else if let error = model.loadError, !model.isLoading {
                RvErrorState(message: error, title: "Profile didn't load", onRetry: { Task { await model.load(forceRefresh: true) } })
            } else {
                RvSkeleton(radius: 44).frame(width: 88, height: 88)
                ForEach(0..<4, id: \.self) { _ in RvSkeleton().frame(height: 52) }
            }
        }
        .task { if model.profile == nil { await model.load() } }
        .onChange(of: model.profile) { _, p in if draft == nil { draft = p } }
        .onChange(of: primaryPicker) { _, item in loadPhoto(item, into: \.primaryPhoto) }
        .onChange(of: secondaryPicker) { _, item in loadPhoto(item, into: \.secondaryPhoto) }
        .profileAlert("Couldn't save profile", message: $saveError)
        .profileAlert("Photo not added", message: $photoError)
    }

    @ViewBuilder
    private func form(_ d: Binding<UserProfile>) -> some View {
        let p = d.wrappedValue
        HStack(spacing: RvSpace.l) {
            PhotosPicker(selection: $primaryPicker, matching: .images, photoLibrary: .shared()) {
                ProfileAvatar(name: p.displayName, photo: p.primaryPhoto)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "camera.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Rv.onRed)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Rv.red))
                            .overlay(Circle().stroke(Rv.background, lineWidth: 2))
                    }
            }
            .buttonStyle(RvPressStyle(scale: 0.95))
            .accessibilityLabel("Change profile photo")
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                let name = p.displayName.trimmingCharacters(in: .whitespaces)
                Text((name.isEmpty ? "Your name" : name).uppercased()).rvStyle(RvType.displayS)
                    .foregroundStyle(name.isEmpty ? Rv.textDim : Rv.text).lineLimit(2)
                let handle = p.handle.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                Text(handle.isEmpty ? "@yourhandle" : "@\(handle)").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted).lineLimit(1)
                Eyebrow("MEMBER SINCE \(p.memberSince.uppercased())", color: Rv.textDim)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Details")
            ProfileField(label: "DISPLAY NAME", text: d.displayName, placeholder: "Your name", symbol: "person",
                         capitalization: .words, enabled: !isSaving)
            ProfileField(label: "HANDLE", text: d.handle, placeholder: "yourhandle", symbol: "at", enabled: !isSaving,
                         hint: "3–24 characters: letters, numbers, dots or underscores.")
            ProfileField(label: "EMAIL", text: d.email, placeholder: "you@email.com", symbol: "envelope", keyboard: .emailAddress,
                         enabled: !isSaving, hint: "Pass confirmations and receipts go here.")
            ProfileField(label: "CITY", text: d.city, placeholder: "Your city", symbol: "location", capitalization: .words, enabled: !isSaving)
            ProfileField(label: "PHONE NUMBER", text: d.phone, placeholder: "+91 00000 00000", symbol: "phone", keyboard: .phonePad,
                         enabled: !isSaving)
        }

        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Profile photos")
            Text("Add two clear photos. Both are required to appear in Partner matching.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            HStack(spacing: RvSpace.m) {
                photoSlot("Photo 1", p.primaryPhoto, $primaryPicker)
                photoSlot("Photo 2", p.secondaryPhoto, $secondaryPicker)
            }
        }

        chipSection("Personality", "Pick the one that's most you", model.personalityOptions, { $0 == p.personality }) { option in
            d.wrappedValue.personality = p.personality == option ? "" : option
        }
        chipSection("Music taste", "Pick the sounds you love", model.genreOptions, { p.genres.contains($0) }) {
            d.wrappedValue.genres = toggled(p.genres, $0)
        }
        chipSection("Artists and DJs", "Choose the artists you want to match on", model.artistOptions, { p.favoriteArtists.contains($0) }) {
            d.wrappedValue.favoriteArtists = toggled(p.favoriteArtists, $0)
        }
        chipSection("Party styles", "Where you like to lose yourself", model.venueOptions, { p.venues.contains($0) }) {
            d.wrappedValue.venues = toggled(p.venues, $0)
        }

        RvButton("SAVE CHANGES", loading: isSaving) { save() }.padding(.top, RvSpace.s)
    }

    private func toggled(_ list: [String], _ value: String) -> [String] {
        list.contains(value) ? list.filter { $0 != value } : list + [value]
    }

    private func chipSection(_ title: String, _ subtitle: String, _ options: [String], _ isSelected: @escaping (String) -> Bool,
                             onToggle: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                SectionHeader(title)
                Text(subtitle).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            }
            ProfileFlowLayout {
                ForEach(options, id: \.self) { option in
                    ProfileSelectChip(text: option, selected: isSelected(option), enabled: !isSaving) { onToggle(option) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func photoSlot(_ title: String, _ data: Data?, _ selection: Binding<PhotosPickerItem?>) -> some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.m)
        return PhotosPicker(selection: selection, matching: .images, photoLibrary: .shared()) {
            ZStack {
                shape.fill(Rv.surface0)
                if let data, let image = UIImage(data: data) {
                    Color.clear.overlay(Image(uiImage: image).resizable().scaledToFill()).clipShape(shape)
                    Image(systemName: "pencil").font(.system(size: 14, weight: .semibold)).foregroundStyle(Rv.text)
                        .frame(width: 32, height: 32).background(Circle().fill(Rv.scrim))
                        .padding(RvSpace.s)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                } else {
                    VStack(spacing: RvSpace.s) {
                        Image(systemName: "plus").font(.system(size: 22)).foregroundStyle(Rv.text)
                        Text(title).rvStyle(RvType.label).foregroundStyle(Rv.text)
                        Eyebrow("REQUIRED", color: Rv.red)
                    }
                }
            }
            .overlay(shape.stroke(data == nil ? Rv.red.opacity(0.5) : Rv.border,
                                  style: StrokeStyle(lineWidth: 1.5, dash: data == nil ? [6, 6] : [])))
            .frame(maxWidth: .infinity).frame(height: 160)
        }
        .buttonStyle(RvPressStyle())
        .accessibilityLabel(data != nil ? "\(title), selected. Replace photo" : "\(title), required. Choose photo")
    }

    private func save() {
        guard let current = draft, !isSaving else { return }
        saving = true   // before the task, so a double tap can't submit twice
        Task {
            defer { saving = false }
            if await model.save(current) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                saveError = model.errorMessage ?? "Please check your connection and try again."
                model.errorMessage = nil
            }
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?, into keyPath: WritableKeyPath<UserProfile, Data?>) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self), UIImage(data: data) != nil else {
                photoError = "That photo couldn't be read. Choose a different image."
                return
            }
            draft?[keyPath: keyPath] = data
        }
    }
}
