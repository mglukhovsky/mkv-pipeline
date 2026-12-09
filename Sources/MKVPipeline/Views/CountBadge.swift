import SwiftUI

/// A small pill showing a count: tracks per language in the grid, audio tracks in the inspector.
struct CountBadge: View {
    let count: Int

    /// Wide enough for one digit, or for two; larger counts grow with their text.
    static func width(for count: Int) -> CGFloat {
        count < 10 ? 18 : 26
    }

    var body: some View {
        Text("\(count)")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .frame(minWidth: Self.width(for: count))
            .background(.quaternary, in: Capsule())
    }
}
