import MKVPipelineCore
import SwiftUI

/// The grid of MKV files. Columns can be dragged to reorder and shown or
/// hidden from the header's context menu; both are remembered. Rows can be
/// dragged out as files, e.g. onto a player or MKVToolNix.
struct FileTable: View {
    @Bindable var model: AppModel
    @AppStorage("fileTableColumns") private var columns = TableColumnCustomization<LibraryRow>()

    var body: some View {
        Table(
            of: LibraryRow.self, selection: $model.selection,
            sortOrder: $model.sortOrder, columnCustomization: $columns
        ) {
            TableColumn("Filename", value: \.name) { row in
                if let file = row.file {
                    FilenameCell(file: file, roleLabel: row.roleLabel, isArchiving: model.archiveJob(for: file) != nil)
                } else {
                    HeaderCell(row: row)
                        .opacity(model.archiveJobs[row.id] != nil ? 0.5 : 1)
                }
            }
            .width(min: 160, ideal: 320)
            .customizationID("filename")

            TableColumn("Trailer", value: \.trailerSortKey) { row in
                TrailerCell(row: row)
            }
            .width(min: 70, ideal: 210, max: 380)
            .customizationID("trailer")

            TableColumn("File size", value: \.fileSize) { row in
                Text(ByteCountFormatter.string(fromByteCount: row.fileSize, countStyle: .file))
                    .monospacedDigit()
                    .foregroundStyle(row.isHeader ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90, max: 130)
            .customizationID("fileSize")

            TableColumn("Relative path", value: \.relativePath) { row in
                Text(row.relativePath)
                    .truncationMode(.middle)
                    .foregroundStyle(row.isHeader ? .secondary : .primary)
                    .help(row.relativePath)
            }
            .width(min: 120, ideal: 260)
            .customizationID("relativePath")

            // The video columns of a movie's row are those of its one version, when it has just one.
            TableColumn("Segment title", value: \.segmentTitle) { row in
                if let file = row.detailFile {
                    MediaCell(file: file, text: file.segmentTitle)
                } else if row.hasSeveralVersions {
                    MultipleVersionsCell()
                }
            }
            .width(min: 120, ideal: 240)
            .customizationID("segmentTitle")

            TableColumn("Video resolution", value: \.resolutionPixels) { row in
                if let file = row.detailFile {
                    MediaCell(file: file, text: file.resolutionText)
                        .monospacedDigit()
                } else if row.hasSeveralVersions {
                    MultipleVersionsCell()
                }
            }
            .width(min: 90, ideal: 110, max: 160)
            .customizationID("videoResolution")

            TableColumn("Audio tracks", value: \.audioSummary) { row in
                if let file = row.detailFile {
                    AudioTracksCell(file: file)
                } else if row.hasSeveralVersions {
                    MultipleVersionsCell()
                }
            }
            .width(min: 70, ideal: 170)
            .customizationID("audioTracks")
        } rows: {
            LibraryRows(rows: model.visibleRows, model: model)
        }
        // Dragging a row out shows its filename rather than a picture of the whole row.
        .background(FilenameDragImage(rowCount: model.visibleFiles.count))
        // The menu applies to every selected row when the clicked row is one of them.
        .contextMenu(forSelectionType: LibraryRow.ID.self) { ids in
            // A movie's row stands for its file when the movie has only one version.
            let files = model.files(for: ids)
            // Archive moves the folders of the movies that the rows are, or are in.
            let movies = model.movies(for: ids)
            let header = ids.count == 1 ? ids.first.flatMap(model.header(withID:)) : nil
            if let header {
                Button(model.expandedRows.contains(header.id) ? "Collapse" : "Expand") {
                    model.toggleExpansion(of: [header.id])
                }
                Divider()
            }
            if let first = files.first {
                let canModify = files.contains(where: model.canModify)
                Button("Open") { model.open(files) }
                Divider()
                Button("Preview") { model.openPreview(for: first) }
                    .disabled(files.count > 1)
                if files.count == 1, model.movie(withCandidate: first) != nil {
                    Button("Select trailer…") { model.requestTrailerSelection(first) }
                        .disabled(!canModify)
                }
                Button("Edit MKV headers") { model.editHeaders(files) }
                    .disabled(!canModify)
                if files.contains(where: \.hasNFO) {
                    Button("Edit NFO") { model.editNFO(files) }
                }
                Button("Archive…") { model.requestArchive(movies) }
                    .disabled(!model.canRequestArchive(movies))
                Divider()
                Button("Show in Finder") { model.revealInFinder(files) }
            } else {
                if !movies.isEmpty {
                    Button("Archive…") { model.requestArchive(movies) }
                        .disabled(!model.canRequestArchive(movies))
                    Divider()
                }
                if let folder = header?.folderURL {
                    Button("Show in Finder") { model.revealFolder(folder) }
                }
            }
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first else { return }
            if let file = model.file(withID: id) {
                model.openPreview(for: file)
            } else {
                model.toggleExpansion(of: [id])
            }
        }
        .overlay {
            if model.visibleFiles.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .controlBackgroundColor))
                    // Leaves the column headers visible and clickable above the message.
                    .padding(.top, 28)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if model.mkvFolder == nil {
            ContentUnavailableView {
                Label("Choose an MKV folder", systemImage: "folder.badge.plus")
            } description: {
                Text("Pick the folder that holds the MKV files you want to work through.")
            } actions: {
                Button("Choose MKV folder…") { model.chooseMKVFolder() }
            }
        } else if let error = model.scanError {
            ContentUnavailableView(
                "The folder could not be read", systemImage: "exclamationmark.triangle", description: Text(error)
            )
        } else if model.isScanning && model.files.isEmpty {
            ContentUnavailableView("Scanning…", systemImage: "magnifyingglass", description: Text("Looking for MKV files."))
        } else if model.files.isEmpty {
            ContentUnavailableView(
                "No MKV files", systemImage: "film",
                description: Text(
                    model.isRecursive
                        ? "This folder and its subfolders contain no .mkv files."
                        : "This folder contains no .mkv files. Turn on “Include subfolders” to look deeper."
                )
            )
        } else if model.showsOnlyMoviesWithTrailers, model.searchText.isEmpty {
            ContentUnavailableView(
                "No movies with trailers", systemImage: "film.stack",
                description: Text(
                    "No movie in this folder has a trailer or a trailer candidate. "
                        + "Turn off “Has trailers” in the MKV folder menu to list every file."
                )
            )
        } else {
            ContentUnavailableView(
                "No matches", systemImage: "line.3.horizontal.decrease.circle",
                description: Text(
                    model.showsOnlyMoviesWithTrailers
                        ? "No movie with trailers matches the current filter."
                        : "No file matches the current filter."
                )
            )
        }
    }
}

/// The grid's rows: a plain row per video, and a collapsible row per movie, show or season.
private struct LibraryRows: TableRowContent {
    let rows: [LibraryRow]
    let model: AppModel

    var tableRowBody: some TableRowContent<LibraryRow> {
        ForEach(rows) { row in
            if row.isHeader {
                DisclosureTableRow(row, isExpanded: isExpanded(row.id)) {
                    LibraryRows(rows: row.children, model: model)
                }
            } else {
                TableRow(row)
                    // A file URL is what other apps and Finder accept as a dropped file.
                    .itemProvider { row.file.map { NSItemProvider(object: $0.url as NSURL) } }
            }
        }
    }

    private func isExpanded(_ id: LibraryRow.ID) -> Binding<Bool> {
        Binding(
            get: { model.expandedRows.contains(id) },
            set: { expanded in
                if expanded {
                    model.expandedRows.insert(id)
                } else {
                    model.expandedRows.remove(id)
                }
            }
        )
    }
}

/// A movie, show or season: its name and what it holds. Its trailers are in the Trailer column.
private struct HeaderCell: View {
    let row: LibraryRow

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            Text(row.name)
                .fontWeight(.semibold)
                .truncationMode(.middle)
                .layoutPriority(1)
            if !row.contentsSummary.isEmpty {
                Text(row.contentsSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help(row.contentsSummary.isEmpty ? row.name : "\(row.name): \(row.contentsSummary)")
    }

    private var symbol: String {
        switch row.kind {
        case .show: "tv"
        case .movie: "film.stack"
        case .folder, .file: "folder"
        }
    }
}

private struct FilenameCell: View {
    let file: MKVFile
    /// "Trailer", "Trailer candidate"… for a video that belongs to a movie or show.
    let roleLabel: String?
    let isArchiving: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isArchiving {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16)
            } else if case .failed(let reason) = file.media {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .help(reason)
            } else {
                Image(systemName: "film")
                    .foregroundStyle(.secondary)
            }
            Text(file.filename)
                .truncationMode(.middle)
                .help(file.filename)
            if let roleLabel {
                RoleBadge(label: roleLabel)
            }
        }
        .opacity(isArchiving ? 0.5 : 1)
    }
}

/// Audio languages with the number of tracks in each as a badge. Every language takes a slot of
/// the same width, so the first, second… languages line up down the column.
private struct AudioTracksCell: View {
    let file: MKVFile

    /// Fits a three-letter code such as "und"; longer codes widen their own slot.
    private static let codeWidth: CGFloat = 26
    /// As wide as a two-digit badge, so one- and two-digit counts share a slot.
    private static let badgeSlotWidth: CGFloat = CountBadge.width(for: 10)

    var body: some View {
        let languages = file.audioLanguageCounts
        if languages.isEmpty {
            MediaCell(file: file, text: "")
        } else {
            HStack(spacing: 10) {
                ForEach(languages, id: \.code) { language in
                    HStack(spacing: 4) {
                        Text(language.code)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(minWidth: Self.codeWidth, alignment: .leading)
                        CountBadge(count: language.count)
                            .frame(minWidth: Self.badgeSlotWidth, alignment: .leading)
                    }
                }
            }
            // Never squeezed: in a narrow column the row is cut at the edge instead of the numbers.
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(
                languages
                    .map { "\(MediaFormatting.languageName($0.code)): \($0.count) \($0.count == 1 ? "track" : "tracks")" }
                    .joined(separator: "\n")
            )
        }
    }
}

/// The Trailer column. A trailer's or trailer candidate's row shows that video's dimensions; a
/// movie's or show's row shows its trailer's dimensions and how many candidates it has. In front
/// of the dimensions goes one sign: a yellow warning if the video is less than 1000 pixels wide,
/// otherwise a green checkmark if it is the settled trailer.
private struct TrailerCell: View {
    let row: LibraryRow

    var body: some View {
        HStack(spacing: 5) {
            if row.isHeader {
                header
            } else if row.role == .trailer || row.role == .trailerCandidate {
                // A candidate of good size has no sign; the space is kept so the dimensions line up.
                sign(isLowResolution: row.isLowResolutionTrailer, isSettled: row.role == .trailer)
                Text(row.trailerColumnText)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .help(help)
    }

    @ViewBuilder private var header: some View {
        let lowResolution = row.lowResolutionTrailers
        let trailer = row.trailerDimensions
        if let trailer {
            sign(isLowResolution: lowResolution.contains { $0.role == .trailer }, isSettled: true)
            // In a narrow column the candidates give way before the trailer does.
            Text(trailer)
                .layoutPriority(1)
        }
        if let candidates = row.candidatesText {
            // Toned down: these are still to be decided on.
            if trailer != nil {
                Text("·").foregroundStyle(.secondary)
            }
            if lowResolution.contains(where: { $0.role == .trailerCandidate }) {
                sign(isLowResolution: true, isSettled: false)
            }
            Text(candidates)
                .foregroundStyle(.secondary)
        }
        if trailer == nil, row.candidatesText == nil {
            Text(row.trailerSummary)
                .foregroundStyle(.secondary)
        }
    }

    /// The warning sign or, failing that, the checkmark, in a slot of the same width either way.
    private func sign(isLowResolution: Bool, isSettled: Bool) -> some View {
        Group {
            if isLowResolution {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            } else if isSettled {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Color.clear
            }
        }
        .frame(width: 16, height: 14)
        .fixedSize()
        .layoutPriority(2)
    }

    private var help: String {
        let limit = "less than \(LibraryRow.minimumTrailerWidth) pixels wide"
        guard row.isHeader else {
            var lines = [row.trailerColumnText]
            if row.role == .trailer { lines.append("This is the selected trailer") }
            if row.isLowResolutionTrailer { lines.append("Low resolution: \(limit)") }
            return lines.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        var lines = [row.trailerSummary]
        if row.hasTrailer { lines.append("The trailer has been selected") }
        let lowResolution = row.lowResolutionTrailers
        if !lowResolution.isEmpty {
            let names = lowResolution.map { "\($0.name) (\($0.file?.resolutionText ?? ""))" }.joined(separator: ", ")
            lines.append("Low resolution, \(limit): \(names)")
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Stands in for a video's details in the row of a movie that has more than one version.
private struct MultipleVersionsCell: View {
    var body: some View {
        Text("Multiple versions")
            .italic()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help("This movie has more than one version; expand it to see each one's details")
    }
}

/// A cell whose value comes from MediaInfo and may still be loading.
private struct MediaCell: View {
    let file: MKVFile
    let text: String

    var body: some View {
        switch file.media {
        case .pending:
            Text("…").foregroundStyle(.tertiary)
        case .failed:
            Text(MediaFormatting.placeholder).foregroundStyle(.tertiary)
        case .loaded:
            if text.isEmpty {
                Text(MediaFormatting.placeholder).foregroundStyle(.tertiary)
            } else {
                Text(text).help(text)
            }
        }
    }
}
