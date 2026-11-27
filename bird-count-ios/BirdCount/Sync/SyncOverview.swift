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

    /// Observations Sync Now can deliver right now: cloud-dirty records
    /// (when signed in) plus records queued for paired devices in range.
    /// Queues for absent devices are excluded — nothing can clear them until
    /// the device is back — and surface via `awayQueues` instead.
    var queuedCount: Int {
        Self.deliverableCount(
            cloudDirty: cloudAuth.isSignedIn ? observations.dirtyIds : [],
            peers: pairedPeers.peers,
            present: autoSync.presentPeerIDs
        )
    }

    /// Paired devices out of range that have records waiting for them.
    var awayQueues: [(name: String, count: Int)] {
        Self.awayQueues(peers: pairedPeers.peers, present: autoSync.presentPeerIDs)
    }

    static func deliverableCount(cloudDirty: Set<UUID>, peers: [PairedPeer], present: Set<UUID>) -> Int {
        var ids = cloudDirty
        for peer in peers where present.contains(peer.id) { ids.formUnion(peer.pendingIds) }
        return ids.count
    }

    static func awayQueues(peers: [PairedPeer], present: Set<UUID>) -> [(name: String, count: Int)] {
        peers
            .filter { !present.contains($0.id) && !$0.pendingIds.isEmpty }
            .map { ($0.displayName, $0.pendingIds.count) }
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

    /// `statusLine` plus what is waiting for out-of-range devices, e.g.
    /// "Up to date · 52 waiting for iPad". For the sync sheet's summary.
    func detailStatusLine(now: Date = Date()) -> String {
        guard hasTargets, !isActive, !cloudFailed else { return statusLine(now: now) }
        let away = awayQueues.map {
            String(format: Strings.Sync.Status.waitingForDevice.string, $0.count, $0.name)
        }
        return ([statusLine(now: now)] + away).joined(separator: " · ")
    }

    /// Sync every destination now: the cloud (if signed in) and each paired
    /// device currently in range.
    func syncAll() {
        if cloudAuth.isSignedIn {
            Task { await cloudSync.syncNow(store: observations) }
        }
        autoSync.syncNowWithPresentPeers()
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
