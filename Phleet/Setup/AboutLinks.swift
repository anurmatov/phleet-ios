import SwiftUI

struct AboutLinks: View {
    var body: some View {
        Link("about.website", destination: URL(string: "https://phleet.org")!)
        Link("about.phoneSetup", destination: URL(string: "https://phleet.org/docs/phone-setup-code.html")!)
        Link("about.source", destination: URL(string: "https://github.com/anurmatov/phleet")!)
        Link("about.privacy", destination: URL(string: "https://phleet.org/privacy.html")!)
    }
}
