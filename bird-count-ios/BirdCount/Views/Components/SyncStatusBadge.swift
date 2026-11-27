import SwiftUI

/// Compact header badge showing sync activity. Always visible: a static icon
/// with a state dot (queued / failed) when idle, a spinner during a transfer.
/// Tap opens a menu — status line, Sync Now, Sync Details… (the full
/// `SyncStatusSheet`).
struct SyncStatusBadge: View {
    @Environment(ObservationStore.self) private var observations
    @Environment(PairedPeersStore.self) private var pairedPeers
    @Environment(CloudSyncService.self) private var cloudSync
    @Environment(CloudAuthService.self) private var cloudAuth
    @Environment(PeerAutoSyncService.self) private var autoSync

    @State private var showSheet = false

    private var overview: SyncOverview {
        SyncOverview(
            observations: observations,
            pairedPeers: pairedPeers,
            cloudSync: cloudSync,
            cloudAuth: cloudAuth,
            autoSync: autoSync
        )
    }

    var body: some View {
        let overview = overview
        Menu {
            Section(overview.statusLine()) {
                if overview.hasTargets {
                    Button {
                        overview.syncAll()
                    } label: {
                        Label(Strings.Sync.syncNow.string, systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(overview.isActive)
                }
                Button {
                    showSheet = true
                } label: {
                    Label(Strings.Sync.details.string, systemImage: "info.circle")
                }
            }
        } label: {
            badgeIcon(overview)
        }
        .accessibilityLabel(accessibilityText(overview))
        .sheet(isPresented: $showSheet) {
            SyncStatusSheet()
        }
    }

    private func badgeIcon(_ overview: SyncOverview) -> some View {
        Group {
            if overview.isActive {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "arrow.2.circlepath")
                    .font(.headline)
            }
        }
        .padding(8)
        .background(Circle().fill(Color(.secondarySystemBackground)))
        .foregroundStyle(.secondary)
        .overlay(alignment: .topTrailing) {
            if !overview.isActive, let color = overview.indicator.color {
                Circle()
                    .fill(color)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
            }
        }
    }

    private func accessibilityText(_ overview: SyncOverview) -> String {
        if overview.isActive {
            return String(format: Strings.Sync.badgeSyncing.string, overview.queuedCount)
        }
        return overview.statusLine()
    }
}

extension SyncOverview.Indicator {
    /// Status dot color; nil when there is nothing to flag.
    var color: Color? {
        switch self {
        case .none: return nil
        case .queued: return .accentColor
        case .failed: return .orange
        }
    }
}

#if DEBUG
#Preview("Idle") {
    let store = ObservationStore()
    let auth = CloudAuthService()
    let peers = PairedPeersStore()
    return SyncStatusBadge()
        .environment(store)
        .environment(peers)
        .environment(auth)
        .environment(CloudSyncService(auth: auth))
        .environment(PeerAutoSyncService(
            observationStore: store,
            settingsStore: SettingsStore(),
            pairedPeers: peers
        ))
        .padding()
}

#Preview("Queued") {
    let store = ObservationStore()
    store.addObservation("amecro")
    store.addObservation("norcar")
    let auth = CloudAuthService()
    let peers = PairedPeersStore()
    return SyncStatusBadge()
        .environment(store)
        .environment(peers)
        .environment(auth)
        .environment(CloudSyncService(auth: auth))
        .environment(PeerAutoSyncService(
            observationStore: store,
            settingsStore: SettingsStore(),
            pairedPeers: peers
        ))
        .padding()
}
#endif
