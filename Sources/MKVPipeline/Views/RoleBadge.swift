import SwiftUI

/// What a video is to its movie or show — "Movie", "Trailer", "Trailer candidate"… — as a small capsule.
struct RoleBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }
}
