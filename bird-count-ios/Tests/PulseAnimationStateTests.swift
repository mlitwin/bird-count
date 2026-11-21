import Foundation
import Testing
@testable import BirdCount

@MainActor
struct PulseAnimationStateTests {
    @Test
    func triggerMarksEverySpeciesInTheSet() {
        let state = PulseAnimationState()
        state.trigger(speciesIds: ["amecro", "norcar"])
        #expect(Set(state.pulseStarts.keys) == ["amecro", "norcar"])

        state.trigger(speciesIds: [String]())
        #expect(state.pulseStarts.count == 2)
    }

    /// Re-adding a species that is still pulsing must change its start so
    /// rows observing it restart the pulse (the old edge-triggered flag
    /// stayed `true` and the second add showed nothing).
    @Test
    func retriggerRestartsPulse() async throws {
        let state = PulseAnimationState()
        state.trigger(speciesId: "amecro")
        let first = try #require(state.pulseStarts["amecro"])
        try await Task.sleep(for: .milliseconds(20))
        state.trigger(speciesId: "amecro")
        let second = try #require(state.pulseStarts["amecro"])
        #expect(second > first)
    }
}
