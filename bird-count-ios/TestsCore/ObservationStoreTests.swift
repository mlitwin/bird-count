import Foundation
import Testing
@testable import BirdCountCore

struct ObservationStoreTests {
    @Test
    func countsAggregate() throws {
        let store = ObservationStore(testing: true)
        store.clearAll()
        store.addObservation("amecro", count: 1)
        store.addObservation("amecro", count: 2)
        #expect(store.count(for: "amecro") == 3)
        #expect(store.totalIndividuals == 3)
        #expect(store.totalSpeciesObserved == 1)
    }

    // MARK: - Observation number HWM tests

    @Test func hwmServerAdvancesBothHWMs() {
        let store = ObservationStore(testing: true)
        store.advanceServerSyncedHWM(to: 50)
        #expect(store.serverSyncedHWM == 50)
        #expect(store.localObservationNumberMax == 50)
        // Must not regress below the current value
        store.advanceServerSyncedHWM(to: 30)
        #expect(store.serverSyncedHWM == 50)
        #expect(store.localObservationNumberMax == 50)
        store.advanceServerSyncedHWM(to: 100)
        #expect(store.serverSyncedHWM == 100)
        #expect(store.localObservationNumberMax == 100)
    }

    @Test func hwmP2PAdvancesLocalMaxOnly() {
        let store = ObservationStore(testing: true)
        store.advanceServerSyncedHWM(to: 50)
        store.advanceLocalObservationNumberMax(to: 75)
        #expect(store.localObservationNumberMax == 75)
        #expect(store.serverSyncedHWM == 50) // server HWM must not move on P2P receipt
    }

    @Test func applyServerObservationNumbersSetsInPlace() {
        let store = ObservationStore(testing: true)
        store.addObservation("amecro", count: 1)
        let id = store.observations.first!.id

        store.applyServerObservationNumbers([(id: id, number: 42)])

        #expect(store.findRecord(by: id)?.data.observationNumber == 42)
        #expect(store.localObservationNumberMax == 42)
        // The applied path stamps numbers from the push response; it must NOT
        // advance serverSyncedHWM (only the ordered pull stream does that).
        #expect(store.serverSyncedHWM == 0)
    }

    @Test func hwmPersistsAcrossReload() throws {
        let suiteName = "hwm-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store1 = ObservationStore(testing: false, defaults: defaults)
        store1.advanceServerSyncedHWM(to: 77)
        store1.advanceLocalObservationNumberMax(to: 99)

        let store2 = ObservationStore(testing: false, defaults: defaults)
        #expect(store2.serverSyncedHWM == 77)
        #expect(store2.localObservationNumberMax == 99)
    }

    // MARK: - Save order (records durable before sync position)

    private func pulledDTO() -> ObservationRecordDTO {
        let end = Date(timeIntervalSince1970: 1_782_900_000)
        return ObservationRecordDTO(
            id: UUID(), parentId: nil, taxonId: "amecro",
            begin: end, end: end, count: 1,
            location: nil, observer: "test", status: .completed,
            updatedAt: end
        )
    }

    /// MainActor: the coalesced persist hops through main, so the main
    /// runloop cannot turn between the merge and the "relaunch" below —
    /// only the ordering guarantee can make the record land.
    @MainActor
    @Test func hwmAdvanceMakesMergedRecordsDurable() throws {
        let suiteName = "save-order-hwm-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store1 = ObservationStore(testing: false, defaults: defaults)
        let dto = pulledDTO()
        store1.mergeDTOs([dto], markDirty: false)
        store1.advanceServerSyncedHWM(to: 5)

        let store2 = ObservationStore(testing: false, defaults: defaults)
        #expect(store2.serverSyncedHWM == 5)
        #expect(store2.observations.contains { $0.id == dto.id })
    }

    @MainActor
    @Test func cursorAdvanceMakesMergedRecordsDurable() throws {
        let suiteName = "save-order-cursor-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store1 = ObservationStore(testing: false, defaults: defaults)
        let dto = pulledDTO()
        store1.mergeDTOs([dto], markDirty: false)
        store1.cloudSyncCursor = "1782900000000"

        let store2 = ObservationStore(testing: false, defaults: defaults)
        #expect(store2.cloudSyncCursor == "1782900000000")
        #expect(store2.observations.contains { $0.id == dto.id })
    }

    // MARK: - Deferred load (protected data unavailable at launch)

    @MainActor
    @Test func unloadedStoreNeverOverwritesPersistedState() throws {
        let suiteName = "deferred-load-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let original = ObservationStore(testing: false, defaults: defaults)
        original.addObservation("amecro")
        original.cloudSyncCursor = "123"
        original.flushPendingPersist()

        // Simulates a pre-unlock launch: state not read, then mutated.
        let early = ObservationStore(loadNow: false, defaults: defaults)
        #expect(!early.isLoaded)
        early.mergeDTOs([pulledDTO()], markDirty: true)
        early.cloudSyncCursor = "999"
        early.flushPendingPersist()

        let reloaded = ObservationStore(testing: false, defaults: defaults)
        #expect(reloaded.observations.count == 1)
        #expect(reloaded.observations.first?.taxonId == "amecro")
        #expect(reloaded.cloudSyncCursor == "123")
    }

    @Test func loadIfNeededReadsPersistedStateOnce() throws {
        let suiteName = "deferred-load-once-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let original = ObservationStore(testing: false, defaults: defaults)
        original.addObservation("amecro")
        original.flushPendingPersist()

        let deferred = ObservationStore(loadNow: false, defaults: defaults)
        #expect(deferred.observations.isEmpty)
        deferred.loadIfNeeded()
        #expect(deferred.isLoaded)
        #expect(deferred.observations.count == 1)
        deferred.addObservation("norcar")
        deferred.loadIfNeeded()  // no-op: must not reload over the new record
        #expect(deferred.observations.count == 2)
    }
}
