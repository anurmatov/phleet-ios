import SwiftUI

struct AboutView: View {
    var body: some View {
        List {
            Section {
                Text("root.title")
                    .font(.headline)

                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text("about.version \(version) \(build)")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Text("about.private.summary")
            } header: {
                Text("about.private.title")
            }

            Section {
                projectLink("about.website", "https://phleet.org", .aboutWebsite)
                projectLink("about.phoneSetup", "https://phleet.org/docs/phone-setup-code.html", .aboutPhoneSetup)
                projectLink("about.source", "https://github.com/anurmatov/phleet", .aboutSource)
                projectLink("about.privacy", "https://phleet.org/privacy.html", .aboutPrivacy)
            } header: {
                Text("about.links")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text("about.open"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func projectLink(
        _ title: LocalizedStringKey,
        _ destination: String,
        _ identifier: AccessibilityIdentifier
    ) -> some View {
        Link(title, destination: URL(string: destination)!)
            .accessibilityIdentifier(identifier.identifier)
            .accessibilityLabel(identifier.localizedLabel)
    }
}
