import Foundation
import Network
import UIKit

/// Manual cloud sync: gather dirty records -> chunked POST /v1/sync ->
/// LWW-apply pulled changes -> advance cursor -> clear pushed dirty ids.
///
/// Cursor semantics: the server's pull is strictly-after-cursor. We rewind the
/// stored cursor a few seconds to absorb server/client clock skew — re-delivered
/// records are absorbed by the store's idempotent LWW merge. Numbered records are
/// also covered by the HWM drain loop, but the rewind remains for legacy
/// unnumbered records that are not indexed in the observationNumber GSI.
@Observable
@MainActor
public final class CloudSyncService {
    public enum SyncState: Equatable {
        case idle
        case syncing(String)
        case failure(String)
    }

    public private(set) var state: SyncState = .idle
    public private(set) var lastSyncDate: Date?
    public private(set) var lastStats: ObservationStore.MergeStatistics?
    /// Any usable network path (wifi or cellular).
    public private(set) var isOnline = false
    /// Cellular or personal hotspot — status display only.
    public private(set) var isExpensive = false
    /// Low Data Mode is on for the current path.
    public private(set) var isConstrained = false

    /// User preference: sync automatically when signed in and online.
    public var autoSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoSyncEnabled, forKey: Self.autoSyncKey)
            if autoSyncEnabled { requestSync(after: Self.triggerDebounce) }
        }
    }

    public let auth: CloudAuthService

    private static let pushChunkSize = 100 // sync.schema.json maxItems
    private static let cursorRewindMs: Int64 = 5000
    private static let lastSyncKey = "CloudLastSyncDate"
    private static let clientIdKey = "CloudClientId"
    private static let autoSyncKey = "CloudAutoSyncEnabled"
    /// Network restored: sync soon (coalesces path flapping).
    static let triggerDebounce: TimeInterval = 3
    /// After a local mutation: let a counting session settle first.
    static let mutationDebounce: TimeInterval = 30
    /// App opened: skip the sync if one succeeded this recently.
    static let foregroundThrottle: TimeInterval = 10
    /// Background flush: don't start another pass with less time than this.
    static let minBackgroundPassTime: TimeInterval = 10

    private var pathMonitor: NWPathMonitor?
    /// The first path update arrives just after launch; it starts the
    /// launch sync immediately rather than after the restore debounce.
    private var awaitingFirstPath = true
    private var pendingSyncTask: Task<Void, Never>?
    /// The sync currently running, so callers can wait on or cancel it.
    private var inFlight: Task<Void, Never>?
    private var backgroundFlushTask: Task<Void, Never>?
    private weak var autoSyncStore: ObservationStore?
    private var dirtyObserver: NSObjectProtocol?

    public init(auth: CloudAuthService) {
        self.auth = auth
        autoSyncEnabled = UserDefaults.standard.object(forKey: Self.autoSyncKey) as? Bool ?? true
        lastSyncDate = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date
    }

    /// Stable per-install id sent as clientId on sync requests.
    private var clientId: String {
        if let existing = UserDefaults.standard.string(forKey: Self.clientIdKey) { return existing }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: Self.clientIdKey)
        return fresh
    }

    public var isSyncing: Bool {
        if case .syncing = state { return true }
        return false
    }

    // MARK: Auto sync

    /// Start the auto-sync triggers: network restoration (NWPathMonitor; the
    /// first update doubles as the launch sync) and local mutations (store
    /// notification, long debounce). The app's scenePhase observer calls
    /// syncOnForeground / syncOnBackground.
    public func activateAutoSync(store: ObservationStore) {
        guard autoSyncStore == nil else { return }
        autoSyncStore = store

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let expensive = path.isExpensive
            let constrained = path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                let cameOnline = online && !self.isOnline
                let isFirst = self.awaitingFirstPath
                self.awaitingFirstPath = false
                self.isOnline = online
                self.isExpensive = expensive
                self.isConstrained = constrained
                if cameOnline { self.requestSync(after: isFirst ? 0 : Self.triggerDebounce) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "org.antoninus.birdcount.pathmonitor"))
        pathMonitor = monitor

        dirtyObserver = NotificationCenter.default.addObserver(
            forName: ObservationStore.didMarkDirtyNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.requestSync(after: Self.mutationDebounce)
            }
        }
    }

    /// Debounced sync: coalesces bursts of triggers; a later request
    /// replaces a pending one. No-op unless `canAutoSync` holds at fire time.
    public func requestSync(after delay: TimeInterval = 3) {
        guard autoSyncEnabled, auth.isSignedIn else { return }
        pendingSyncTask?.cancel()
        pendingSyncTask = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, let store = self.autoSyncStore else { return }
            guard self.canAutoSync(store: store), !self.isSyncing else { return }
            await self.syncNow(store: store)
        }
    }

    /// App opened: sync right away so the user sees new data, unless a
    /// sync just succeeded.
    public func syncOnForeground() {
        if let last = lastSyncDate, Date().timeIntervalSince(last) < Self.foregroundThrottle { return }
        requestSync(after: 0)
    }

    /// App backgrounded: push anything queued before iOS suspends the app
    /// (~30s grace), instead of leaving it for the mutation debounce, which
    /// would never fire while suspended. Synchronous so the assertion is
    /// held before the scene-phase handler returns.
    public func syncOnBackground() {
        guard let store = autoSyncStore, canAutoSync(store: store), !store.dirtyIds.isEmpty,
              backgroundFlushTask == nil else { return }
        pendingSyncTask?.cancel()

        let assertion = BackgroundAssertion(name: "CloudSyncFlush") { [weak self] in
            self?.backgroundFlushTask?.cancel()
        }
        backgroundFlushTask = Task { @MainActor [weak self] in
            defer {
                self?.backgroundFlushTask = nil
                assertion.end()
            }
            // Two passes: the second catches records dirtied while an
            // already-running sync (or the first pass) was in flight.
            for _ in 0..<2 {
                guard let self else { return }
                await self.inFlight?.value
                guard !Task.isCancelled, self.canAutoSync(store: store), !store.dirtyIds.isEmpty,
                      UIApplication.shared.backgroundTimeRemaining > Self.minBackgroundPassTime
                else { break }
                await self.syncNow(store: store)
            }
            store.flushPendingPersist()
        }
    }

    /// Gate for every automatic trigger. Any network is fine (deltas are a
    /// few KB) except that in Low Data Mode the first-ever sync — a full
    /// pull of the shared pool — waits for an explicit Sync Now.
    private func canAutoSync(store: ObservationStore) -> Bool {
        guard autoSyncEnabled, auth.isSignedIn, isOnline, store.isLoaded else { return false }
        if isConstrained && store.cloudSyncCursor == nil { return false }
        return true
    }

    /// Recovery sync: forget the cursor and HWMs so the next sync re-uploads every
    /// local record and re-pulls the entire cloud pool from zero. Both sides
    /// merge idempotently, so this is always safe — just chatty. For devices
    /// whose cursor has advanced past records they never received.
    public func resyncAll(store: ObservationStore) async {
        guard !isSyncing else { return }
        store.cloudSyncCursor = nil
        store.resetSyncHWMs()
        await syncNow(store: store)
    }

    public func syncNow(store: ObservationStore) async {
        guard auth.isSignedIn else {
            state = .failure(Strings.Cloud.signInToSync.string)
            return
        }
        guard store.isLoaded, !isSyncing else { return }
        state = .syncing(Strings.Cloud.preparing.string)

        // Keep the process alive if the user backgrounds the app mid-sync
        // (~30s grace); on expiry the sync is cancelled. An interrupted sync
        // is safe regardless — dirty ids clear only on server ack.
        let assertion = BackgroundAssertion(name: "CloudSync") { [weak self] in
            self?.inFlight?.cancel()
        }
        let task = Task { @MainActor in await self.performSync(store: store) }
        inFlight = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        inFlight = nil
        assertion.end()
    }

    private func performSync(store: ObservationStore) async {
        do {
            let api = CloudAPIClient(auth: auth)

            // Never synced: everything this device has needs to upload.
            if store.cloudSyncCursor == nil {
                store.markAllDirty()
            }

            // flatDTOs is parents-before-children; keep that order so the
            // server never pages a child ahead of its in-flight parent.
            let dirty = store.dirtyIds
            let toPush = store.flatDTOs().filter { dirty.contains($0.id) }

            // Dirty IDs with no corresponding tree record can never be uploaded or
            // server-acked, so they would stay stuck forever. Collect them now for
            // pruning after a successful sync.
            let toPushIds = Set(toPush.map { $0.id })
            let ghostDirtyIds = dirty.subtracting(toPushIds)

            var cursor = Self.rewound(store.cloudSyncCursor)
            var merged = ObservationStore.MergeStatistics()

            // Push in chunks; each round trip also pulls a delta page.
            var chunks = stride(from: 0, to: toPush.count, by: Self.pushChunkSize).map {
                Array(toPush[$0..<min($0 + Self.pushChunkSize, toPush.count)])
            }
            if chunks.isEmpty { chunks = [[]] } // pull-only sync

            for (index, chunk) in chunks.enumerated() {
                state = .syncing(String(format: Strings.Cloud.syncingChunk.string, index + 1, chunks.count))
                var req = SyncRequestBody(clientId: clientId, cursor: cursor, changes: chunk)
                req.serverSyncedObservationNumberHWM = store.serverSyncedHWM
                let response = try await api.sync(req)
                let acknowledged = response.applied
                    .filter { $0.result == "applied" || $0.result == "stale" }
                    .map { $0.id }
                store.clearDirty(acknowledged)
                // mergeDTOs first: echo records hit duplicatesSkipped (same updatedAt),
                // preserving any observationNumber already in the working copy.
                accumulate(&merged, store.mergeDTOs(response.changes, markDirty: false))
                let responseMax = response.changes.compactMap(\.observationNumber).max() ?? 0
                store.advanceServerSyncedHWM(to: responseMax)
                // Apply server-assigned numbers to pushed records after the merge so
                // applyServerObservationNumbers triggers only one rebuildDerived() per chunk.
                let numberedApplied = response.applied.compactMap { e -> (id: UUID, number: Int)? in
                    guard e.result == "applied", let n = e.observationNumber else { return nil }
                    return (e.id, n)
                }
                store.applyServerObservationNumbers(numberedApplied)
                cursor = response.cursor

                // Drain remaining delta pages on the last chunk via HWM-primary pull.
                if index == chunks.count - 1 {
                    var hasMore = response.hasMore
                    while hasMore {
                        state = .syncing(Strings.Cloud.downloading.string)
                        let page = try await api.observations(hwm: store.serverSyncedHWM)
                        // Guard: GSI-based HWM pull cannot return hasMore=true with empty changes,
                        // but break defensively to avoid an infinite loop if the server misbehaves.
                        guard !page.changes.isEmpty else { break }
                        accumulate(&merged, store.mergeDTOs(page.changes, markDirty: false))
                        let pageMax = page.changes.compactMap(\.observationNumber).max() ?? 0
                        store.advanceServerSyncedHWM(to: pageMax)
                        cursor = page.cursor
                        hasMore = page.hasMore
                    }
                }
            }

            if !ghostDirtyIds.isEmpty {
                print("[CloudSync] pruning \(ghostDirtyIds.count) ghost dirty IDs not found in local tree: \(ghostDirtyIds.map { $0.uuidString }.joined(separator: ", "))")
                store.clearDirty(ghostDirtyIds)
            }

            store.cloudSyncCursor = cursor
            lastStats = merged
            lastSyncDate = Date()
            UserDefaults.standard.set(lastSyncDate, forKey: Self.lastSyncKey)
            state = .idle
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                // Background time ran out. Nothing is lost (dirty ids clear
                // only on ack); the next sync picks up where this one stopped.
                state = .idle
            } else if !auth.isSignedIn {
                // A failed token refresh signs the user out (see
                // CloudAuthService); surface that as a re-auth prompt.
                state = .failure(Strings.Cloud.sessionExpired.string)
            } else {
                state = .failure(error.localizedDescription)
            }
        }
    }

    private func accumulate(_ total: inout ObservationStore.MergeStatistics, _ new: ObservationStore.MergeStatistics) {
        total.imported += new.imported
        total.updated += new.updated
        total.duplicatesSkipped += new.duplicatesSkipped
        total.orphansHeld = new.orphansHeld
    }

    private static func rewound(_ cursor: String?) -> String {
        guard let cursor, let value = Int64(cursor) else { return "0" }
        return String(max(0, value - cursorRewindMs))
    }
}

/// A `beginBackgroundTask` assertion that ends exactly once: either by
/// `end()` or on expiry, after running `onExpire` (which should cancel the
/// work it protects).
@MainActor
private final class BackgroundAssertion {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String, onExpire: @escaping @MainActor () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // Expiration handlers run on the main thread; the system
            // requires endBackgroundTask before it force-ends the assertion.
            MainActor.assumeIsolated {
                onExpire()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
