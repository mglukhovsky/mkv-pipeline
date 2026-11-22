import MKVPipelineCore
import SwiftUI

/// Asks which library the movies should be archived to. A library that already holds a movie of
/// the same name is shown with the reason and cannot be chosen.
struct ArchiveSheet: View {
    let movies: [LibraryRow]
    let libraries: [ArchiveLibrary]
    let onChoose: (ArchiveLibrary) -> Void

    @Environment(\.dismiss) private var dismiss
    /// Why each library cannot take the movies; looked up on disk once, when the dialog opens.
    @LocalState private var obstacles: [ArchiveLibrary.ID: String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(movies.count == 1
                    ? "The movie's folder, with everything in it, is moved into the library you choose:"
                    : "Each movie's folder, with everything in it, is moved into the library you choose:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(libraries) { library in
                        row(for: library)
                    }
                }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear { obstacles = Self.obstacles(for: movies, in: libraries) }
    }

    private func row(for library: ArchiveLibrary) -> some View {
        let obstacle = obstacles?[library.id]
        return Button {
            onChoose(library)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "archivebox")
                    .font(.system(size: 20))
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(library.name)
                        .fontWeight(.semibold)
                    Text(library.path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let obstacle {
                        Label(obstacle, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        // Not offered until it is known to be free, nor if it is not.
        .disabled(obstacles == nil || obstacle != nil)
        .help(obstacle ?? "Move to \(library.path)")
    }

    private var title: String {
        movies.count == 1 ? "Archive “\(movies[0].name)”" : "Archive \(movies.count) movies"
    }

    /// For each library that cannot take every movie, the reason for the first that it cannot.
    static func obstacles(for movies: [LibraryRow], in libraries: [ArchiveLibrary]) -> [ArchiveLibrary.ID: String] {
        var obstacles: [ArchiveLibrary.ID: String] = [:]
        for library in libraries {
            let reasons = movies.compactMap { $0.folderURL }.compactMap { library.obstacle(toArchiving: $0) }
            guard let first = reasons.first else { continue }
            obstacles[library.id] = reasons.count == 1 ? first : "\(first) So do \(reasons.count - 1) more of these movies."
        }
        return obstacles
    }
}

/// Asks what to call a folder that is being added as an archive library.
struct AddLibrarySheet: View {
    let folder: URL
    let onAdd: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @LocalState private var name = ""
    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add archive library")
                .font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField(folder.lastPathComponent, text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($isNameFocused)
                        .onSubmit(add)
                }
                GridRow {
                    Text("Folder").foregroundStyle(.secondary)
                    Text(folder.path)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Archived movies are moved into this folder, each in its own folder.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add library", action: add)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            name = folder.lastPathComponent
            isNameFocused = true
        }
    }

    private func add() {
        onAdd(name)
        dismiss()
    }
}
