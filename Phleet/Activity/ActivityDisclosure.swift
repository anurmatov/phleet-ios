import Foundation
import SwiftUI

struct ActivityDisclosure<Header: View, Detail: View>: View {
    @Binding var expanded: Bool
    @ViewBuilder var header: () -> Header
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        DisclosureGroup(isExpanded: $expanded, content: detail, label: header)
    }
}

enum ActivityElapsed {
    static func text(from start: Date, to end: Date) -> String {
        let seconds = end.timeIntervalSince(start)
        return Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
