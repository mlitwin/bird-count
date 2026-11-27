import Foundation

/// Combined sync status across the cloud and paired devices, for the header
/// badge, its menu, and the summary row of the sync sheet.
@MainActor
struct SyncOverview {
    enum Indicator: Equatable {
        case none
        case queued
        case failed
    }

    let observations: ObservationStore
    let pairedPeers: PairedPeersStore
    let cloudSync: CloudSyncService
    let cloudAuth: CloudAuthService
    let autoSync: PeerAutoSyncService

    /// Somewhere to sync to: signed in, or at least one paired device.
    var hasTargets: Bool {
        cloudAuth.isSignedIn || !pairedPeers.peers.isEmpty
    }

    var isActive: Bool {
        cloudSync.isSyncing || autoSync.isExchanging
    }

    var cloudFailed: Bool {
        if case .failure = cloudSync.state { return true }
        return false
    }

    /// Observations not yet delivered to some destination. Cloud-dirty
    /// records only count when signed in — otherwise there is nowhere to
    /// deliver them.
    var queuedCount: Int {
        var ids = cloudAuth.isSignedIn ? observations.dirtyIds : []
        for peer in pairedPeers.peers { ids.formUnion(peer.pendingIds) }
        return ids.count
    }

    /// Most recent successful delivery to any destination.
    var lastSyncDate: Date? {
        let dates = [cloudSync.lastSyncDate, autoSync.lastAutoSyncDate]
            + pairedPeers.peers.map(\.lastSyncDate)
        return dates.compactMap { $0 }.max()
    }

    var indicator: Indicator {
        guard hasTargets else { return .none }
        if cloudFailed { return .failed }
        return queuedCount > 0 ? .queued : .none
    }

    /// One-line status for the badge menu and the sheet's summary row.
    func statusLine(now: Date = Date()) -> String {
        if !hasTargets { return Strings.Sync.Status.notSetUp.string }
        if isActive { return Strings.Sync.Status.syncing.string }
        if cloudFailed { return Strings.Sync.Status.failed.string }
        if queuedCount > 0 { return String(format: Strings.Sync.Status.waiting.string, queuedCount) }
        guard let last = lastSyncDate else { return Strings.Sync.Status.upToDate.string }
        return String(format: Strings.Sync.Status.synced.string, Self.relative(last, now: now))
    }

    /// Sync every destination now: the cloud (if signed in) and each paired
    /// device currently in range.
    func syncAll() {
        if cloudAuth.isSignedIn {
            Task { await cloudSync.syncNow(store: observations) }
        }
        for id in autoSync.presentPeerIDs {
            autoSync.syncNow(peerID: id)
        }
    }

    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    static func relative(_ date: Date, now: Date = Date()) -> String {
        formatter.localizedString(for: date, relativeTo: now)
    }
}
