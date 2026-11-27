import SwiftUI

/// Full-screen sync sheet — mirrors the Settings sheet style.
/// Summary (status + Sync Now) first, then per-destination detail: cloud,
/// paired devices, account, and global Re-sync All.
struct SyncStatusSheet: View {
    @Environment(ObservationStore.self) private var observations
    @Environment(PairedPeersStore.self) private var pairedPeers
    @Environment(CloudSyncService.self) private var cloudSync
    @Environment(CloudAuthService.self) private var cloudAuth
    @Environment(PeerAutoSyncService.self) private var autoSync
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var showPairSheet = false
    @State private var signInError: String?
    @State private var showResyncConfirmation = false

    private var overview: SyncOverview {
        SyncOverview(
            observations: observations,
            pairedPeers: pairedPeers,
            cloudSync: cloudSync,
            cloudAuth: cloudAuth,
            autoSync: autoSync
        )
    }

    private var emailBinding: Binding<String> {
        Binding(get: { settings.loginEmail }, set: { settings.loginEmail = $0 })
    }

    var body: some View {
        NavigationStack {
            List {
                summarySection
                cloudSection
                pairedDevicesSection
                accountSection
                resyncAllSection
            }
            .navigationTitle(Strings.Sync.Panel.title.string)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Strings.General.close.string) { dismiss() }
                }
            }
            .confirmationDialog(
                Strings.Sync.Panel.resyncAllConfirmTitle.string,
                isPresented: $showResyncConfirmation,
                titleVisibility: .visible
            ) {
                Button(Strings.Sync.Panel.resyncAll.string) {
                    if cloudAuth.isSignedIn {
                        Task { await cloudSync.resyncAll(store: observations) }
                    }
                    for peer in pairedPeers.peers {
                        pairedPeers.resetPending(for: peer.id, store: observations)
                        if autoSync.presentPeerIDs.contains(peer.id) {
                            autoSync.syncNow(peerID: peer.id)
                        }
                    }
                }
                Button(Strings.General.cancel.string, role: .cancel) {}
            } message: {
                Text(Strings.Sync.Panel.resyncAllConfirmMessage.string)
            }
        }
        .sheet(isPresented: $showPairSheet) {
            PairDeviceSheet()
        }
    }

    // MARK: - Summary section

    @ViewBuilder
    private var summarySection: some View {
        let overview = overview
        Section {
            HStack(spacing: 8) {
                if overview.isActive {
                    ProgressView().controlSize(.small)
                } else {
                    Circle()
                        .fill(summaryColor(overview))
                        .frame(width: 8, height: 8)
                }
                Text(overview.statusLine())
                    .foregroundStyle(.secondary)
            }

            if overview.hasTargets {
                Button {
                    overview.syncAll()
                } label: {
                    Text(Strings.Sync.syncNow.string)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(overview.isActive)
            }
        }
    }

    private func summaryColor(_ overview: SyncOverview) -> Color {
        switch overview.indicator {
        case .failed: return .orange
        case .queued: return .accentColor
        case .none: return overview.hasTargets ? .green : Color(.secondaryLabel)
        }
    }

    // MARK: - Cloud section

    @ViewBuilder
    private var cloudSection: some View {
        Section {
            if cloudAuth.isSignedIn {
                // Connection status
                HStack(spacing: 8) {
                    Circle()
                        .fill(cloudStatusColor)
                        .frame(width: 8, height: 8)
                    Text(cloudStatusLabel)
                        .foregroundStyle(.secondary)
                }

                if case .syncing(let msg) = cloudSync.state {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(msg).foregroundStyle(.secondary)
                    }
                }

                if cloudSync.isConstrained && observations.cloudSyncCursor == nil {
                    Text(Strings.Sync.Panel.lowDataFirstSync.string)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                // Queue count
                HStack {
                    Text(Strings.User.queuedForUpload.string)
                    Spacer()
                    Text("\(observations.dirtyIds.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                // Last sync
                HStack {
                    Text(Strings.Sync.Panel.lastSync.string)
                    Spacer()
                    Text(cloudSync.lastSyncDate.map { SyncOverview.relative($0) } ?? Strings.Sync.Panel.never.string)
                        .foregroundStyle(.secondary)
                }

                Toggle(Strings.Sync.Panel.autoSync.string, isOn: Binding(
                    get: { cloudSync.autoSyncEnabled },
                    set: { cloudSync.autoSyncEnabled = $0 }
                ))

                // Re-upload All (cloud only; "Re-sync All" below covers cloud + peers)
                Button(Strings.Sync.Panel.reuploadAll.string) {
                    Task { await cloudSync.resyncAll(store: observations) }
                }
                .foregroundStyle(.orange)
                .disabled(cloudSync.isSyncing)
            } else {
                Button(Strings.Sync.Panel.signInWithApple.string) {
                    signInError = nil
                    Task {
                        do { try await cloudAuth.signIn() }
                        catch { signInError = error.localizedDescription }
                    }
                }
                if let signInError {
                    Text(signInError).font(.footnote).foregroundStyle(.red)
                }
            }
        } header: {
            Text(Strings.Sync.Panel.cloud.string)
        }
    }

    // MARK: - Paired devices section

    @ViewBuilder
    private var pairedDevicesSection: some View {
        Section {
            ForEach(pairedPeers.peers) { peer in
                PeerRows(peer: peer)
            }
            Button {
                showPairSheet = true
            } label: {
                Label(Strings.Sync.pairNewDevice.string, systemImage: "link.badge.plus")
            }
        } header: {
            Text(Strings.Sync.pairedDevices.string)
        } footer: {
            Text(Strings.Sync.pairExplanation.string)
        }
    }

    // MARK: - Account section

    @ViewBuilder
    private var accountSection: some View {
        Section {
            // Email address used as observer identifier
            TextField(Strings.User.emailPlaceholder.string, text: emailBinding)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .autocapitalization(.none)
                .disableAutocorrection(true)

            if cloudAuth.isSignedIn {
                HStack {
                    Text(Strings.Sync.Panel.appleID.string)
                    Spacer()
                    Text(cloudAuth.accountEmail ?? Strings.Sync.Panel.signedIn.string)
                        .foregroundStyle(.secondary)
                }
                Button(Strings.Sync.Panel.signOut.string, role: .destructive) { cloudAuth.signOut() }
            }
        } header: {
            Text(Strings.Sync.Panel.account.string)
        }
    }

    // MARK: - Re-sync All section

    @ViewBuilder
    private var resyncAllSection: some View {
        let hasTargets = overview.hasTargets
        Section {
            Button(Strings.Sync.Panel.resyncAll.string) {
                showResyncConfirmation = true
            }
            .foregroundStyle(hasTargets ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
            .disabled(!hasTargets)
        }
    }

    // MARK: - Cloud status helpers

    private var cloudStatusColor: Color {
        if case .failure = cloudSync.state { return .orange }
        if cloudSync.isOnline && cloudSync.autoSyncEnabled { return .green }
        return .yellow
    }

    private var cloudStatusLabel: String {
        if case .failure(let msg) = cloudSync.state { return msg }
        guard cloudSync.isOnline else { return Strings.Sync.Panel.offline.string }
        var label = cloudSync.isExpensive ? Strings.Sync.Panel.cellular.string : Strings.Sync.Panel.wifi.string
        if cloudSync.isConstrained {
            label = String(format: Strings.Sync.Panel.lowDataMode.string, label)
        }
        if !cloudSync.autoSyncEnabled {
            label = String(format: Strings.Sync.Panel.autoSyncOff.string, label)
        }
        return label
    }
}

// MARK: - Peer rows

private struct PeerRows: View {
    let peer: PairedPeer

    @Environment(ObservationStore.self) private var observations
    @Environment(PairedPeersStore.self) private var pairedPeers
    @Environment(PeerAutoSyncService.self) private var autoSync

    private var isPresent: Bool { autoSync.presentPeerIDs.contains(peer.id) }

    var body: some View {
        // Name + presence
        HStack {
            Image(systemName: "iphone").foregroundStyle(.tint)
            Text(peer.displayName)
            Spacer()
            Circle()
                .fill(isPresent ? Color.green : Color(.secondaryLabel))
                .frame(width: 8, height: 8)
            Text(isPresent ? Strings.Sync.Panel.nearby.string : Strings.Sync.Panel.away.string)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        // Queue count
        HStack {
            Text(Strings.Sync.Panel.queued.string)
            Spacer()
            Text("\(peer.pendingIds.count)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }

        // Last sync
        HStack {
            Text(Strings.Sync.Panel.lastSync.string)
            Spacer()
            Text(peer.lastSyncDate.map { SyncOverview.relative($0) } ?? Strings.Sync.Panel.never.string)
                .foregroundStyle(.secondary)
        }

        // Sync Now (present peers only)
        if isPresent {
            Button(Strings.Sync.syncNow.string) {
                autoSync.syncNow(peerID: peer.id)
            }
        }

        // Re-sync
        Button(Strings.Sync.Panel.resync.string) {
            pairedPeers.resetPending(for: peer.id, store: observations)
            if isPresent { autoSync.syncNow(peerID: peer.id) }
        }
        .foregroundStyle(.orange)

        // Unpair
        Button(Strings.Sync.unpair.string, role: .destructive) {
            pairedPeers.unpair(peer.id)
        }
    }
}

#if DEBUG
#Preview {
    let store = ObservationStore()
    store.addObservation("amecro")
    store.addObservation("norcar")
    let auth = CloudAuthService()
    let peers = PairedPeersStore()
    let settingsStore = SettingsStore()
    return SyncStatusSheet()
        .environment(store)
        .environment(peers)
        .environment(auth)
        .environment(CloudSyncService(auth: auth))
        .environment(PeerAutoSyncService(
            observationStore: store,
            settingsStore: settingsStore,
            pairedPeers: peers
        ))
        .environment(settingsStore)
}
#endif
