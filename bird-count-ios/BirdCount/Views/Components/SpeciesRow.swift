import SwiftUI
import Observation

/// Shared observable state for species-row feedback animations.
/// Injected via environment so only SpeciesRow re-renders on animation changes,
/// not SpeciesListView, SpeciesListContent, or BottomAnchoredScrollView.
@Observable final class PulseAnimationState {
    enum Kind: Equatable {
        /// Confirms the user's own add: full-row green pulse.
        case local
        /// A merge changed the count: brief accent highlight on the badge only.
        case remote
    }

    struct Pulse: Equatable {
        let start: Date
        let kind: Kind
    }

    /// Fade-in, a hold at full intensity (so it registers on device screens),
    /// then fade-out.
    struct Timing {
        let fadeIn: Double
        let hold: Double
        let fadeOut: Double
        var total: Double { fadeIn + hold + fadeOut }
    }

    static func timing(_ kind: Kind) -> Timing {
        switch kind {
        case .local: return Timing(fadeIn: 0.3, hold: 0.6, fadeOut: 1.7)
        case .remote: return Timing(fadeIn: 0.2, hold: 0.3, fadeOut: 0.7)
        }
    }

    /// Active pulse per species id. Rows read this as *state*, not as an
    /// edge: a row created after the trigger (the list's `.id` teardown on
    /// filter clear, or a LazyVStack row materialized late) still sees its
    /// pulse and runs the remainder of it. The start changes on every
    /// trigger, so re-adding a species that is still pulsing restarts it.
    private(set) var pulses: [String: Pulse] = [:]

    @MainActor func trigger(speciesId: String, kind: Kind = .local) {
        trigger(speciesIds: [speciesId], kind: kind)
    }

    @MainActor func trigger(speciesIds: some Collection<String>, kind: Kind = .local) {
        let pulse = Pulse(start: Date(), kind: kind)
        // One assignment: each mutation of an observed property notifies
        // every row.
        var updated = pulses
        var ids: Set<String> = []
        for id in speciesIds {
            // A remote change never replaces a running local confirmation.
            if kind == .remote, updated[id]?.kind == .local { continue }
            updated[id] = pulse
            ids.insert(id)
        }
        guard !ids.isEmpty else { return }
        pulses = updated
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.timing(kind).total))
            guard let self else { return }
            // Only expire entries from this trigger; a later re-trigger of the
            // same species has a newer pulse and keeps running.
            let remaining = pulses.filter { !(ids.contains($0.key) && $0.value == pulse) }
            if remaining.count != pulses.count { pulses = remaining }
        }
    }
}

extension View {
    /// Highlight the counts of species that gained records from a merge
    /// (cloud pull, P2P, import) within `dateRange`. Unlike a local add,
    /// this doesn't clear the filter or scroll — a background sync shouldn't
    /// move the list under the user.
    ///
    /// `shownTaxonIds` is read when the merge arrives (after the store has
    /// applied it), and only those species pulse. Rows pick up a pulse that
    /// started before they appeared (needed for a local add's filter clear),
    /// so a hidden species marked here would pulse if its row showed up
    /// moments later, e.g. on clearing the filter, for a change the user
    /// never saw.
    func pulsesMergedRecords(
        from store: ObservationStore,
        in dateRange: DateRange,
        shownTaxonIds: @escaping () -> Set<String>,
        into pulseState: PulseAnimationState
    ) -> some View {
        onReceive(
            NotificationCenter.default
                .publisher(for: ObservationStore.didMergeNewRecordsNotification, object: store)
                .receive(on: DispatchQueue.main)
        ) { note in
            guard let records = note.userInfo?[ObservationStore.mergedRecordsUserInfoKey] as? [ObservationRecordDTO] else { return }
            let inRange = Set(records.filter { $0.end >= dateRange.begin && $0.begin <= dateRange.end }.map(\.taxonId))
            guard !inRange.isEmpty else { return }
            let taxonIds = inRange.intersection(shownTaxonIds())
            DiagnosticsLog.log(.animation, "merge pulse: \(taxonIds.count) of \(inRange.count) in-range taxa shown, from \(records.count) records")
            pulseState.trigger(speciesIds: taxonIds, kind: .remote)
        }
    }
}

/// Coordinates which row (if any) has its left reveal open, so that
/// interacting with any other row automatically closes the open reveal.
@Observable final class RevealCoordinator {
    var openRowId: String? = nil

    func open(_ id: String) { openRowId = id }
    func closeAll() { openRowId = nil }
}

struct SpeciesRow: View {
    let taxon: Taxon
    let count: Int
    /// Who contributed to this count (nil when there are no observations).
    var attribution: ObserverAttribution? = nil
    /// Tap: add a new observation for this species
    let onTap: (Taxon) -> Void
    /// Swipe-right: immediate +1
    let onQuickAdd: (Taxon) -> Void
    /// Swipe-left reveal: Details — navigate to species log; nil = left swipe disabled
    var onDetails: ((Taxon) -> Void)? = nil
    /// Swipe-left reveal: Undo — remove most recent user record; nil = button hidden
    var onUndo: (() -> Void)? = nil

    @Environment(PulseAnimationState.self) private var pulseState
    @Environment(RevealCoordinator.self) private var revealCoordinator
    /// The pulse currently shown, nil when idle.
    @State private var activeKind: PulseAnimationState.Kind? = nil
    /// Animation for the next `activeKind` change, applied only to the
    /// highlight shapes and badge via `.animation(_:value:)`. Never
    /// `withAnimation` here: the pulse starts in the same update as the
    /// add's list re-sort, and a `withAnimation` transaction leaks into that
    /// layout — the list's contentSize then animates and the bottom anchor
    /// creeps.
    @State private var pulseAnimation: Animation? = nil
    /// Schedules this row's fade-out; cancelled when a new pulse starts so a
    /// stale fade-out can't cut the new one short.
    @State private var pulseTask: Task<Void, Never>? = nil

    @State private var rightSwipeOffset: CGFloat = 0
    @State private var leftDragOffset: CGFloat = 0
    @State private var leftRevealOpen: Bool = false

    private let rightSwipeThreshold: CGFloat = 72
    private var leftRevealWidth: CGFloat { onUndo != nil ? 160 : 80 }

    private var pulse: PulseAnimationState.Pulse? {
        pulseState.pulses[taxon.id]
    }

    private var isLocalPulse: Bool { activeKind == .local }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                // Swipe-right reveal: + icon anchored to leading edge
                HStack {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.leading, 24)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.mix(with: .white, by: 0.4)))
                .opacity(min(Double(rightSwipeOffset / rightSwipeThreshold), 1.0))

                // Swipe-left reveal: action buttons anchored to trailing edge
                if onDetails != nil {
                    HStack(spacing: 0) {
                        Spacer()
                        if let undo = onUndo {
                            Button {
                                closeLeftReveal()
                                undo()
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "arrow.uturn.backward").font(.headline)
                                    Text("Undo").font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(width: 80)
                                .frame(maxHeight: .infinity)
                                .background(Color.orange)
                            }
                            .buttonStyle(.plain)
                        }
                        if let details = onDetails {
                            Button {
                                resetGestureState()
                                details(taxon)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "info.circle").font(.headline)
                                    Text("Details").font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(width: 80)
                                .frame(maxHeight: .infinity)
                                .background(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(leftRevealOpen ? 1 : min(Double(leftDragOffset / (leftRevealWidth * 0.5)), 1.0))
                    .allowsHitTesting(leftRevealOpen)
                }

                // Row content — slides based on active gesture
                rowContent
                    .offset(x: rightSwipeOffset - (leftRevealOpen ? leftRevealWidth : leftDragOffset))
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                if leftRevealOpen {
                    closeLeftReveal()
                } else {
                    revealCoordinator.closeAll()
                    onTap(taxon)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 20, coordinateSpace: .local)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else {
                            // The drag has become predominantly vertical — the enclosing
                            // ScrollView is likely about to (or already did) take over the
                            // touch for scrolling, in which case UIKit cancels this gesture
                            // recognizer and `.onEnded` never fires. Reset any partial swipe
                            // reveal now, or it's stuck visible (at whatever opacity it last
                            // reached) until the row is interacted with again. See
                            // docs/live-sim-bug-findings.md #2.
                            if rightSwipeOffset != 0 || leftDragOffset != 0 {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    rightSwipeOffset = 0
                                    leftDragOffset = 0
                                }
                            }
                            return
                        }
                        guard !leftRevealOpen else { return }
                        if value.translation.width > 0 {
                            // Right swipe: close any other open reveal first
                            if revealCoordinator.openRowId != nil {
                                revealCoordinator.closeAll()
                            }
                            rightSwipeOffset = min(value.translation.width, rightSwipeThreshold + 20)
                        } else if onDetails != nil {
                            // Left swipe: only allowed when there are reveal actions
                            leftDragOffset = min(-value.translation.width, leftRevealWidth + 20)
                        }
                    }
                    .onEnded { value in
                        DiagnosticsLog.log(.gesture, "[\(taxon.id)] drag ended: translation=\(value.translation.width),\(value.translation.height) velocity=\(value.velocity.width),\(value.velocity.height) leftRevealOpen=\(leftRevealOpen)")
                        if leftRevealOpen {
                            // While reveal is open, any rightward swipe closes it; ignore quick-add
                            if value.translation.width > 0 { closeLeftReveal() }
                            return
                        }
                        if value.translation.width > 0 {
                            let triggered = value.translation.width >= rightSwipeThreshold
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { rightSwipeOffset = 0 }
                            if triggered {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                onQuickAdd(taxon)
                            }
                        } else if value.translation.width < 0 && onDetails != nil {
                            let shouldOpen = -value.translation.width >= leftRevealWidth * 0.5
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                leftDragOffset = 0
                                leftRevealOpen = shouldOpen
                            }
                            DiagnosticsLog.log(.gesture, "[\(taxon.id)] leftRevealOpen -> \(shouldOpen)")
                            if shouldOpen {
                                revealCoordinator.open(taxon.id)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                        }
                    }
            )
            .onChange(of: revealCoordinator.openRowId) { _, newId in
                // Another row opened its reveal — close ours
                if newId != taxon.id && leftRevealOpen {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                        leftRevealOpen = false
                    }
                }
            }
            // `initial: true` so a row created mid-pulse (rebuilt or lazily
            // materialized) picks it up instead of waiting for a change.
            .onChange(of: pulse, initial: true) { _, newValue in
                runPulse(newValue)
            }

            Divider()
        }
    }

    /// Runs whatever remains of `pulse`: fade in (the part not yet elapsed),
    /// hold, then fade out. A nil pulse is ignored — the state clears an
    /// entry when its pulse is over, by which time this row's own fade-out
    /// has run. A row that first sees a pulse already in its fade-out phase
    /// skips it rather than flashing in and out at once.
    private func runPulse(_ pulse: PulseAnimationState.Pulse?) {
        guard let pulse else { return }
        let timing = PulseAnimationState.timing(pulse.kind)
        let elapsed = Date().timeIntervalSince(pulse.start)
        let holdEnd = timing.fadeIn + timing.hold
        guard elapsed < holdEnd else { return }
        DiagnosticsLog.log(.animation, "[\(taxon.id)] \(pulse.kind) pulse start (elapsed \(elapsed))")
        pulseTask?.cancel()
        pulseAnimation = elapsed < timing.fadeIn ? .easeIn(duration: timing.fadeIn - elapsed) : nil
        activeKind = pulse.kind
        pulseTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(holdEnd - elapsed))
            guard !Task.isCancelled else { return }
            DiagnosticsLog.log(.animation, "[\(taxon.id)] pulse fade-out begin")
            pulseAnimation = .easeOut(duration: timing.fadeOut)
            activeKind = nil
        }
    }

    private func closeLeftReveal() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { leftRevealOpen = false }
        revealCoordinator.closeAll()
    }

    /// Immediate (no animation) full reset — use before navigation so the push
    /// doesn't race with an in-flight close animation and leave residual offset.
    private func resetGestureState() {
        leftRevealOpen = false
        leftDragOffset = 0
        rightSwipeOffset = 0
        revealCoordinator.closeAll()
    }

    /// The icon slot and count badge are always laid out (hidden at count
    /// 0) so a count or attribution change never changes the row's size —
    /// a name re-wrapping would move the bottom-anchored list.
    @ViewBuilder private var rowContent: some View {
        HStack(alignment: .center, spacing: 12) {
            SpeciesRowBasic(taxon: taxon)
            Spacer()
            ObserverIcon(attribution: count > 0 ? attribution : nil)
            CountBadge(count: count, highlighted: activeKind == .remote)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.green.opacity(0.9), lineWidth: isLocalPulse ? 2.5 : 0)
                )
                .animation(pulseAnimation, value: activeKind)
                .opacity(count > 0 ? 1 : 0)
                .accessibilityHidden(count == 0)
                .accessibilityLabel(String(format: Strings.Accessibility.countLabel.string, taxon.commonName, count))
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.green.opacity(isLocalPulse ? 0.28 : 0))
                .animation(pulseAnimation, value: activeKind)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.green.opacity(0.9), lineWidth: isLocalPulse ? 2.5 : 0)
                .animation(pulseAnimation, value: activeKind)
        )
    }
}

private struct SpeciesRowBasic: View {
    let taxon: Taxon

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(taxon.commonName)
                    .font(.title3.weight(.semibold))
                Text(taxon.scientificName)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.8))
            }
        }
    }
}

#if DEBUG
#Preview("Species Row with count") {
    SpeciesRow(
        taxon: Taxon(id: "sample-id", commonName: "American Robin", scientificName: "Turdus migratorius", order: 1, rank: "species", commonness: 3),
        count: 5,
        onTap: { _ in },
        onQuickAdd: { _ in },
        onDetails: { _ in },
        onUndo: {}
    ).padding().environment(PulseAnimationState()).environment(RevealCoordinator())
}

#Preview("Species Row without count") {
    SpeciesRow(
        taxon: Taxon(id: "sample-id-2", commonName: "Rare Warbler", scientificName: "Setophaga rara", order: 2, rank: "species", commonness: 0),
        count: 0,
        onTap: { _ in },
        onQuickAdd: { _ in },
        onDetails: { _ in }
    ).padding().environment(PulseAnimationState()).environment(RevealCoordinator())
}

#Preview("Species Row with pulse") {
    let pulse = PulseAnimationState()
    SpeciesRow(
        taxon: Taxon(id: "sample-id-3", commonName: "Pulsing Warbler", scientificName: "Setophaga pulsans", order: 3, rank: "species", commonness: 1),
        count: 2,
        onTap: { _ in },
        onQuickAdd: { _ in },
        onDetails: { _ in }
    ).padding().environment(pulse).environment(RevealCoordinator())
}
#endif
