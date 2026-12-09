import MKVPipelineCore
import SwiftUI

/// Details and actions for the selected file, or a summary and the same actions for several.
struct InspectorPane: View {
    let model: AppModel

    var body: some View {
        let files = model.selectedFiles
        // What Archive would move: the movies the selection is in.
        let movies = model.selectedMovies
        Group {
            if !files.isEmpty || !movies.isEmpty || model.selectedHeader != nil {
                VStack(spacing: 0) {
                    ScrollView {
                        Group {
                            if files.count == 1 {
                                FileDetails(model: model, file: files[0])
                            } else if files.count > 1 {
                                SelectionSummary(files: files)
                            } else if let header = model.selectedHeader {
                                HeaderSummary(model: model, row: header)
                            } else {
                                MoviesSummary(movies: movies)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !files.isEmpty || !movies.isEmpty {
                        Divider()
                        FileActions(model: model, files: files, movies: movies)
                            .padding(12)
                    }
                }
            } else {
                ContentUnavailableView(
                    "No file selected", systemImage: "film",
                    description: Text("Select an MKV file to see its details and actions.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct FileDetails: View {
    let model: AppModel
    let file: MKVFile

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                EditableTitle(
                    text: file.segmentTitle, subject: "segment title", placeholder: "No segment title", style: .heading,
                    isWriting: model.titleWrites[file.id] == .segmentTitle, canEdit: model.canModify(file)
                ) { model.setSegmentTitle($0, for: file) }
                    // A half-typed title must not carry over to another file.
                    .id(file.id)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(file.filename)
                    Button {
                        model.revealInFinder([file])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                }
                // What the video is to its movie or show, as badged in the grid.
                if let placement = model.placement(of: file), let label = placement.row.roleLabel {
                    HStack(spacing: 6) {
                        RoleBadge(label: label)
                        if let owner = placement.headers.first {
                            Text(owner.name)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)

            FileFacts(file: file)
            Divider()

            switch file.media {
            case .pending:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading media info…").foregroundStyle(.secondary)
                }
            case .failed(let reason):
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .loaded(let details):
                VideoDetails(details: details)
                Divider()
                AudioTracks(model: model, file: file, tracks: details.audioTracks)
                    .id(file.id)
            }
        }
    }
}

/// A title or name followed by a pencil button that turns it into a text field. Return hands the
/// new text to `save`; Esc leaves it as it was.
private struct EditableTitle: View {
    enum Style {
        /// The large bold title at the top of the inspector.
        case heading
        /// A line of body text within a list.
        case row
    }

    let text: String
    /// What is being edited, as in "Edit segment title".
    let subject: String
    /// Shown in grey when there is no text.
    let placeholder: String
    let style: Style
    let isWriting: Bool
    let canEdit: Bool
    let save: (String) -> Void

    @LocalState private var draft: String?
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        if let draft {
            HStack(spacing: 6) {
                TextField(subject.prefix(1).uppercased() + subject.dropFirst(), text: Binding(get: { draft }, set: { self.draft = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .font(style == .heading ? .title3 : .body)
                    .focused($isFieldFocused)
                    .onSubmit(commit)
                    .onExitCommand(perform: cancel)
                    .onAppear { isFieldFocused = true }
                Group {
                    Button(action: commit) {
                        Image(systemName: "checkmark")
                    }
                    .help("Save the \(subject) to the file")
                    Button(action: cancel) {
                        Image(systemName: "xmark")
                    }
                    .help("Keep the current \(subject)")
                }
                .controlSize(style == .heading ? .regular : .small)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(text.isEmpty ? placeholder : text)
                    .font(style == .heading ? .title2.bold() : .body)
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                if isWriting {
                    ProgressView()
                        .controlSize(style == .heading ? .small : .mini)
                        .help("Writing the \(subject) to the file…")
                } else {
                    Button {
                        self.draft = text
                    } label: {
                        Image(systemName: "pencil")
                            .font(style == .heading ? .title3 : .body)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canEdit)
                    .help("Edit \(subject)")
                }
            }
        }
    }

    private func commit() {
        if let draft { save(draft) }
        draft = nil
    }

    private func cancel() {
        draft = nil
    }
}

/// What the inspector shows for a movie, show or season header: where it is and the videos it holds.
private struct HeaderSummary: View {
    let model: AppModel
    let row: LibraryRow

    var body: some View {
        let videos = row.children.flatMap { $0.isHeader ? $0.children : [$0] }
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.name)
                    .font(.title2.bold())
                    .textSelection(.enabled)
                if let folder = row.folderURL {
                    Button {
                        model.revealFolder(folder)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            FactGrid(rows: [
                ("Kind", kind),
                ("Size", size(row.fileSize)),
                ("Path", row.folderURL?.path ?? row.relativePath),
            ])
            Divider()
            HStack(spacing: 6) {
                SectionTitle("Videos")
                CountBadge(count: videos.count)
            }
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(videos) { video in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(video.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(video.relativePath)
                        Text([video.roleLabel, size(video.fileSize)].compactMap { $0 }.joined(separator: " · "))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var kind: String {
        switch row.kind {
        case .movie: "Movie"
        case .show: "TV show"
        case .folder, .file: "Folder"
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// What the inspector shows while several movies with more than one version are selected.
private struct MoviesSummary: View {
    let movies: [LibraryRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(movies.count) movies selected")
                .font(.title2.bold())
            FactGrid(rows: [("Size", ByteCountFormatter.string(fromByteCount: movies.reduce(0) { $0 + $1.fileSize }, countStyle: .file))])
            Divider()
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(movies) { movie in
                    Text(movie.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(movie.relativePath)
                }
            }
        }
    }
}

/// What the inspector shows while several rows are selected.
private struct SelectionSummary: View {
    let files: [MKVFile]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(files.count) files selected")
                .font(.title2.bold())
            FactGrid(rows: [("Size", size(files.reduce(0) { $0 + $1.fileSize }))])
            Divider()
            HStack(spacing: 6) {
                SectionTitle("Files")
                CountBadge(count: files.count)
            }
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(files) { file in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(file.filename)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(file.relativePath)
                        Spacer(minLength: 0)
                        Text(size(file.fileSize))
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
            }
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct SectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }
}

/// Two-column label/value table.
private struct FactGrid: View {
    let rows: [(label: String, value: String)]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(rows, id: \.label) { row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(.secondary)
                        // As wide as the longest label ("Dimensions"), so every section's values line up.
                        .frame(minWidth: 72, alignment: .leading)
                    Text(row.value)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct FileFacts: View {
    let file: MKVFile

    var body: some View {
        FactGrid(rows: [
            ("Size", ByteCountFormatter.string(fromByteCount: file.fileSize, countStyle: .file)),
            ("Path", file.url.path),
            ("Created", format(file.created)),
            ("Modified", format(file.modified)),
        ])
    }

    private func format(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .shortened) ?? MediaFormatting.placeholder
    }
}

private struct VideoDetails: View {
    let details: MediaDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Video")
            FactGrid(rows: rows)
        }
    }

    private var rows: [(label: String, value: String)] {
        var rows = [("Duration", MediaFormatting.duration(details.duration))]
        guard let video = details.video else {
            return rows + [("Codec", "No video track")]
        }
        let bitRate = video.bitRate.map { MediaFormatting.bitRate($0) }
            ?? details.overallBitRate.map { "\(MediaFormatting.bitRate($0)) (whole file)" }
            ?? MediaFormatting.placeholder
        rows += [
            ("Codec", MediaFormatting.videoCodec(video)),
            ("Bitrate", bitRate),
            ("Dimensions", MediaFormatting.dimensions(width: video.width, height: video.height)),
            ("Source", video.source ?? MediaFormatting.placeholder),
        ]
        return rows
    }
}

private struct AudioTracks: View {
    let model: AppModel
    let file: MKVFile
    let tracks: [AudioTrack]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                SectionTitle("Audio tracks")
                if !tracks.isEmpty {
                    CountBadge(count: tracks.count)
                }
            }
            if tracks.isEmpty {
                Text("No audio tracks").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(tracks) { track in
                        if track.id != tracks.first?.id {
                            Divider().opacity(0.5)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            EditableTitle(
                                text: track.title ?? "", subject: "track name", placeholder: "Untitled", style: .row,
                                isWriting: model.titleWrites[file.id] == .audioTrack(track.id),
                                // A track MediaInfo gives no plain track number for cannot be addressed.
                                canEdit: model.canModify(file) && track.trackNumber != nil
                            ) { model.setName($0, of: track, in: file) }
                            Text(summary(of: track))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    /// "Dolby Digital · English · 5.1", leaving out whatever MediaInfo did not report.
    private func summary(of track: AudioTrack) -> String {
        var parts = [track.codec, MediaFormatting.languageName(track.language)].compactMap { $0 }
        if track.channels != nil {
            parts.append(MediaFormatting.channels(count: track.channels, layout: track.channelLayout))
        }
        return parts.joined(separator: " · ")
    }
}

/// The actions, applied to every selected file. Archive applies to the movies those files are in,
/// and is the only action when the selection is a movie that no one file stands for.
private struct FileActions: View {
    let model: AppModel
    let files: [MKVFile]
    let movies: [LibraryRow]

    var body: some View {
        let jobs = movies.compactMap { model.archiveJobs[$0.id] }
        let canModify = files.contains(where: model.canModify)
        let subject = files.count == 1 ? "this file" : "these \(files.count) files"
        VStack(spacing: 8) {
            if let job = jobs.first {
                HStack(spacing: 8) {
                    ProgressView(value: jobs.reduce(0) { $0 + $1.fraction } / Double(jobs.count)) {
                        Text(jobs.count == 1 ? "Archiving to \(job.library.name)…" : "Archiving \(jobs.count) movies…")
                            .font(.callout)
                    }
                    Button("Cancel") { model.cancelArchive(of: movies) }
                        .controlSize(.small)
                }
            }
            if !files.isEmpty {
                actionButton("Preview", systemImage: "play.rectangle") {
                    model.openPreview(for: files[0])
                }
                .disabled(files.count != 1)
                .help(files.count == 1 ? "Play this file in the floating preview window" : "Select a single file to preview it")

                if files.count == 1, let movie = model.movie(withCandidate: files[0]) {
                    actionButton("Select trailer…", systemImage: "checkmark.circle") {
                        model.requestTrailerSelection(files[0])
                    }
                    .disabled(!canModify)
                    .help("Make this file the trailer of “\(movie.name)” and remove the movie's other trailer candidates")
                }

                actionButton("Edit MKV headers", systemImage: "slider.horizontal.3") {
                    model.editHeaders(files)
                }
                .disabled(!canModify)
                .help("Open \(subject) in MKVToolNix's header editor")

                // Only videos that tinyMediaManager has written an NFO for have one to edit.
                if files.contains(where: \.hasNFO) {
                    actionButton("Edit NFO", systemImage: "doc.text") {
                        model.editNFO(files)
                    }
                    .help(files.count == 1 ? "Open this file's NFO in its default editor" : "Open the NFO of each of these files that has one")
                }
            }

            actionButton("Archive…", systemImage: "archivebox") {
                model.requestArchive(movies)
            }
            .disabled(!model.canRequestArchive(movies))
            .help(archiveHelp)
        }
    }

    private var archiveHelp: String {
        if movies.isEmpty {
            return "Only a movie can be archived: a folder holding a video with an NFO of the same name"
        }
        if !movies.contains(where: model.hasTrailer) {
            return movies.count == 1
                ? "“\(movies[0].name)” has no trailer yet. Select a trailer before archiving it."
                : "None of these movies has a trailer yet. Select their trailers before archiving them."
        }
        return movies.count == 1
            ? "Move “\(movies[0].name)”, the folder and everything in it, to an archive library"
            : "Move the folders of these \(movies.count) movies to an archive library"
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(.large)
    }
}
