import Foundation
import Testing
@testable import BirdCount

/// Queue accounting for the sync badge: only what Sync Now can deliver
/// counts; absent peers' queues are reported separately.
@MainActor
struct SyncOverviewTests {

    private func peer(_ name: String, pending: Set<UUID>) -> PairedPeer {
        PairedPeer(id: UUID(), displayName: name, publicKey: Data(), pairedAt: Date(), pendingIds: pending)
    }

    @Test func deliverableCountExcludesAbsentPeers() {
        let shared = UUID()
        let nearby = peer("Phone", pending: [shared, UUID()])
        let away = peer("iPad", pending: Set((0..<52).map { _ in UUID() }))

        let count = SyncOverview.deliverableCount(
            cloudDirty: [shared],
            peers: [nearby, away],
            present: [nearby.id]
        )

        #expect(count == 2)  // union: shared id counted once, iPad queue excluded
        let awayQueues = SyncOverview.awayQueues(peers: [nearby, away], present: [nearby.id])
        #expect(awayQueues.map(\.name) == ["iPad"])
        #expect(awayQueues.map(\.count) == [52])
    }

    @Test func emptyAbsentQueuesAreNotReported() {
        let idle = peer("iPad", pending: [])
        #expect(SyncOverview.deliverableCount(cloudDirty: [], peers: [idle], present: []) == 0)
        #expect(SyncOverview.awayQueues(peers: [idle], present: []).isEmpty)
    }
}
