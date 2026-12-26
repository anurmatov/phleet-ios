import PhotosUI
import SwiftUI

struct ProfileAvatarSection: View {
    let store: AvatarStore
    let fallbackID: String?
    @State private var profile: AvatarSession?
    @State private var version: String?
    @State private var item: PhotosPickerItem?
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        Section("Profile photo") {
            let name = profile?.displayName ?? String(localized: "You")
            AvatarView(name: name, locator: AvatarLocator(
                id: profile?.userId ?? fallbackID ?? "", kind: "user", version: version
            ), size: 48)
            PhotosPicker(selection: $item, matching: .images) {
                Label("Choose photo", systemImage: "photo")
            }
            if version != nil {
                Button("Remove photo", role: .destructive) { Task { await change(to: nil) } }
            }
            if failed { Text("Could not update your photo.").foregroundStyle(.secondary) }
        }
        .disabled(busy)
        .task {
            if let session = try? await store.profile(), !Task.isCancelled {
                profile = session
                version = session.avatarVersion
            }
        }
        .onChange(of: item) { _, item in
            guard let item else { return }
            Task {
                defer { self.item = nil }
                guard let source = try? await item.loadTransferable(type: Data.self),
                      let photo = ImagePreparation.avatarJPEG(from: source) else {
                    failed = true
                    return
                }
                await change(to: photo)
            }
        }
    }

    private func change(to data: Data?) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do { version = try await store.updateProfile(jpeg: data) }
        catch { failed = true }
    }
}
