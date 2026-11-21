import SwiftUI
import Observation

/// Shared observable state for the species-row pulse animation.
/// Injected via environment so only SpeciesRow re-renders on animation changes,
/// not SpeciesListView, SpeciesListContent, or BottomAnchoredScrollView.
@Observable final class PulseAnimationState {
    /// Fade-in, then a hold at full intensity, then fade-out — timings shared
    /// with SpeciesRow's `isPulsing` animation below so the visual and the
    /// clear-timer stay in sync. Previously fade-out began immediately after
    /// fade-in with no hold, so the highlight was only ever at full intensity
    /// for an instant — reported as "less prominent" on-device than on
    /// Simulator (see docs/live-sim-bug-findings.md #3; same color/opacity on
    /// both, but device screens (True Tone, ambient dimming) need a longer
    /// look at peak intensity to register).
    static let fadeInDuration: Double = 0.3
    static let holdDuration: Double = 0.6
    static let fadeOutDuration: Double = 1.7
    static let totalDuration: Double = fadeInDuration + holdDuration + fadeOutDuration

    /// Start time of each active pulse, keyed by species id. Rows read this
    /// as *state*, not as an edge: a row created after the trigger (the list's
    /// `.id` teardown on filter clear, or a LazyVStack row materialized late)
    /// still sees its pulse and runs the remainder of it. The start time also
    /// changes on every trigger, so re-adding a species that is still pulsing
    /// restarts its pulse. Several species can pulse at once (sync merges).
    private(set) var pulseStarts: [String: Date] = [:]

    @MainActor func trigger(speciesId: String) {
        trigger(speciesIds: [speciesId])
    }

    @MainActor func trigger(speciesIds: some Collection<String>) {
        guard !speciesIds.isEmpty else { return }
        let start = Date()
        let ids = Set(speciesIds)
        // One assignment: each mutation of an observed property notifies
        // every row.
        var updated = pulseStarts
        for id in ids { updated[id] = start }
        pulseStarts = updated
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.totalDuration))
            guard let self else { return }
            // Only expire entries from this trigger; a later re-trigger of the
            // same species has a newer start and keeps pulsing.
            let remaining = pulseStarts.filter { !(ids.contains($0.key) && $0.value == start) }
            if remaining.count != pulseStarts.count { pulseStarts = remaining }
        }
    }
}

extension View {
    /// Pulse the rows of species that gained records from a merge (cloud
    /// pull, P2P, import) within `dateRange`. Unlike a local add, this
    /// doesn't clear the filter or scroll — a background sync shouldn't move
    /// the list under the user.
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
            pulseState.trigger(speciesIds: taxonIds)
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
    /// Who contributed to this count, when synced users are involved
    /// (nil = only the current user's observations — no badge).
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
    @State private var isPulsing = false
    /// Animation for the next `isPulsing` change, applied only to the
    /// highlight shapes via `.animation(_:value:)`. Never `withAnimation`
    /// here: the pulse starts in the same update as the add's list re-sort,
    /// and a `withAnimation` transaction leaks into that layout — the list's
    /// contentSize then animates and the bottom anchor creeps (see
    /// docs/live-sim-bug-findings.md #1).
    @State private var pulseAnimation: Animation? = nil
    /// Schedules this row's fade-out; cancelled when a new pulse starts so a
    /// stale fade-out can't cut the new one short.
    @State private var pulseTask: Task<Void, Never>? = nil

    @State private var rightSwipeOffset: CGFloat = 0
    @State private var leftDragOffset: CGFloat = 0
    @State private var leftRevealOpen: Bool = false

    private let rightSwipeThreshold: CGFloat = 72
    private var leftRevealWidth: CGFloat { onUndo != nil ? 160 : 80 }

    private var pulseStart: Date? {
        pulseState.pulseStarts[taxon.id]
    }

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
            .onChange(of: pulseStart, initial: true) { _, newValue in
                runPulse(startedAt: newValue)
            }

            Divider()
        }
    }

    /// Runs whatever remains of the pulse that began at `start`: fade in (the
    /// part not yet elapsed), hold, then fade out. A nil start is ignored —
    /// the store clears an entry when its pulse is over, by which time this
    /// row's own fade-out has run. A row that first sees a pulse already in
    /// its fade-out phase skips it rather than flashing in and out at once.
    private func runPulse(startedAt start: Date?) {
        guard let start else { return }
        let elapsed = Date().timeIntervalSince(start)
        let fadeIn = PulseAnimationState.fadeInDuration
        let holdEnd = fadeIn + PulseAnimationState.holdDuration
        guard elapsed < holdEnd else { return }
        DiagnosticsLog.log(.animation, "[\(taxon.id)] pulse start (elapsed \(elapsed))")
        pulseTask?.cancel()
        pulseAnimation = elapsed < fadeIn ? .easeIn(duration: fadeIn - elapsed) : nil
        isPulsing = true
        pulseTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(holdEnd - elapsed))
            guard !Task.isCancelled else { return }
            DiagnosticsLog.log(.animation, "[\(taxon.id)] pulse fade-out begin")
            pulseAnimation = .easeOut(duration: PulseAnimationState.fadeOutDuration)
            isPulsing = false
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

    @ViewBuilder private var rowContent: some View {
        HStack(alignment: .center, spacing: 12) {
            SpeciesRowBasic(taxon: taxon)
            Spacer()
            if count > 0 {
                if let symbol = attribution?.symbolName {
                    Image(systemName: symbol)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(
                            attribution?.includesCurrentUser == true
                                ? Strings.Sync.includesSynced.string
                                : Strings.Sync.fromSyncedUsers.string
                        )
                }
                CountBadge(count: count)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.green.opacity(0.9), lineWidth: isPulsing ? 2.5 : 0)
                            .animation(pulseAnimation, value: isPulsing)
                    )
                    .accessibilityLabel(String(format: Strings.Accessibility.countLabel.string, taxon.commonName, count))
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.green.opacity(isPulsing ? 0.28 : 0))
                .animation(pulseAnimation, value: isPulsing)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.green.opacity(0.9), lineWidth: isPulsing ? 2.5 : 0)
                .animation(pulseAnimation, value: isPulsing)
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
