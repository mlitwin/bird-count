import SwiftUI

/// Rectangular count badge shared by SpeciesRow and ObservationRecordView.
/// At least three digits wide, so a count gaining a digit doesn't change the
/// row's layout; count changes roll in place.
struct CountBadge: View {
    let count: Int
    /// Brighter fill: the remote-change highlight.
    var highlighted: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Text(verbatim: "888").hidden().accessibilityHidden(true)
            Text("\(count)")
                .contentTransition(.numericText(value: Double(count)))
                .animation(reduceMotion ? nil : .snappy, value: count)
        }
        .font(.headline.monospacedDigit())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(highlighted ? 0.4 : 0.15)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 1))
    }
}
