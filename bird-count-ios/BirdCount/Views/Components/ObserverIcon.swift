import SwiftUI

/// Person icon for who contributed a count: one figure for one person, two
/// for several, filled when the current user is among them. The slot is
/// always laid out (empty when `attribution` is nil) so the row never
/// reflows when attribution appears or changes.
struct ObserverIcon: View {
    let attribution: ObserverAttribution?

    @ScaledMetric(relativeTo: .caption2) private var width: CGFloat = 22

    var body: some View {
        Image(systemName: attribution?.symbolName ?? "person.2")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(width: width)
            .opacity(attribution == nil ? 0 : 1)
            .accessibilityHidden(attribution == nil)
            .accessibilityLabel(label)
    }

    private var label: String {
        switch attribution {
        case .mine: return Strings.Sync.observerMine.string
        case .others(1): return Strings.Sync.observerOneOther.string
        case .others: return Strings.Sync.fromSyncedUsers.string
        case .mixed: return Strings.Sync.includesSynced.string
        case nil: return ""
        }
    }
}
