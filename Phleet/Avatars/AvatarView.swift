import SwiftUI
import UIKit

private struct AvatarStoreKey: EnvironmentKey {
    static let defaultValue: AvatarStore? = nil
}

extension EnvironmentValues {
    var avatarStore: AvatarStore? {
        get { self[AvatarStoreKey.self] }
        set { self[AvatarStoreKey.self] = newValue }
    }
}

struct AvatarView: View {
    let name: String
    let locator: AvatarLocator
    var size: CGFloat

    @Environment(\.avatarStore) private var store

    private struct LoadKey: Equatable {
        let store: ObjectIdentifier?
        let locator: AvatarLocator
    }

    init(name: String, locator: AvatarLocator, size: CGFloat = 30) {
        self.name = name
        self.locator = locator
        self.size = size
    }

    var body: some View {
        let image = store?.data(for: locator).flatMap { UIImage(data: $0) }
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .accessibilityIdentifier("avatar.photo")
            } else {
                Text(verbatim: initials)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(tint.opacity(0.23))
                    .accessibilityIdentifier("avatar.initials")
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityLabel(Text(verbatim: name))
        .task(id: LoadKey(store: store.map(ObjectIdentifier.init), locator: locator)) {
            await store?.load(locator)
        }
    }

    private var initials: String {
        let letters = name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    private var tint: Color {
        let colors: [Color] = [.blue, .green, .purple, .orange, .pink, .teal]
        let hash = locator.id.utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }
        return colors[hash]
    }
}
