import Foundation
import Testing
@testable import BirdCount

@MainActor
struct PulseAnimationStateTests {
    @Test
    func triggerMarksEverySpeciesInTheSet() {
        let state = PulseAnimationState()
        state.trigger(speciesIds: ["amecro", "norcar"])
        #expect(Set(state.pulses.keys) == ["amecro", "norcar"])

        state.trigger(speciesIds: [String]())
        #expect(state.pulses.count == 2)
    }

    /// Re-adding a species that is still pulsing must change its pulse so
    /// rows observing it restart.
    @Test
    func retriggerRestartsPulse() async throws {
        let state = PulseAnimationState()
        state.trigger(speciesId: "amecro")
        let first = try #require(state.pulses["amecro"])
        try await Task.sleep(for: .milliseconds(20))
        state.trigger(speciesId: "amecro")
        let second = try #require(state.pulses["amecro"])
        #expect(second.start > first.start)
    }

    /// A merge arriving during the user's own add keeps the local
    /// confirmation; a local add replaces a remote highlight.
    @Test
    func localTakesPrecedenceOverRemote() {
        let state = PulseAnimationState()
        state.trigger(speciesId: "amecro")
        state.trigger(speciesIds: ["amecro", "norcar"], kind: .remote)
        #expect(state.pulses["amecro"]?.kind == .local)
        #expect(state.pulses["norcar"]?.kind == .remote)

        state.trigger(speciesId: "norcar")
        #expect(state.pulses["norcar"]?.kind == .local)
    }
}
