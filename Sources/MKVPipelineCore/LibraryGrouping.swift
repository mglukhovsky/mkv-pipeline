import Foundation

/// What a video is to the movie or show whose folder it sits in.
public enum VideoRole: Hashable, Sendable {
    /// A movie file or episode: it has an NFO of the same name beside it.
    case main
    /// `trailer.mkv` or `<name>-trailer.mkv`.
    case trailer
    /// Another video in the folder itself or in `trailers/`: possibly a trailer, not yet named as one.
    case trailerCandidate
    /// A video in some other subfolder, e.g. `extras`.
    case other(folder: String)

    var rank: Int {
        switch self {
        case .main: 0
        case .trailer: 2
        case .trailerCandidate: 3
        case .other: 4
        }
    }
}

/// One row of the grid: a video, or a header for a movie, a show, or a folder inside a show.
public struct LibraryRow: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case file, movie, show, folder
    }

    /// The file's path for a video; `"folder:" + path` for a header.
    public let id: String
    public let kind: Kind
    /// Filename for a video, folder name for a header.
    public let name: String
    /// Relative to the scanned folder.
    public let relativePath: String
    public let file: MKVFile?
    public let folderURL: URL?
    public let role: VideoRole?
    /// "Movie", "Version", "Episode", "Trailer", "Trailer candidate", or a subfolder's name.
    public let roleLabel: String?
    public var children: [LibraryRow]

    public var isHeader: Bool { kind != .file }

    /// Every video in this row, in display order.
    public var files: [MKVFile] {
        if let file { return [file] }
        return children.flatMap(\.files)
    }

    /// This row with only the videos that pass `isIncluded`; `nil` if none are left. A header keeps
    /// its identity, so a movie stays a movie while a filter hides some of its videos.
    public func filtered(_ isIncluded: (MKVFile) -> Bool) -> LibraryRow? {
        if let file { return isIncluded(file) ? self : nil }
        var copy = self
        copy.children = children.compactMap { $0.filtered(isIncluded) }
        return copy.children.isEmpty ? nil : copy
    }

    /// This row's ID and those of everything beneath it.
    public var allIDs: [String] {
        [id] + children.flatMap(\.allIDs)
    }

    /// The one video a movie's row stands for: set while the movie has exactly one version, i.e. one
    /// video with an NFO. Trailers and candidates do not count.
    public var soleVersion: MKVFile? {
        guard kind == .movie else { return nil }
        let versions = children.filter { $0.role == .main }
        return versions.count == 1 ? versions[0].file : nil
    }

    /// True for a movie with more than one version, which has no one file to speak for it.
    public var hasSeveralVersions: Bool {
        kind == .movie && children.count { $0.role == .main } > 1
    }

    /// The video whose details the row shows in the grid: its own, or a movie's only version.
    public var detailFile: MKVFile? { file ?? soleVersion }

    /// The videos beneath a header, however deep.
    private var videos: [LibraryRow] {
        children.flatMap { $0.isHeader ? $0.videos : [$0] }
    }

    private func count(_ role: VideoRole) -> Int {
        videos.count { $0.role == role }
    }

    private static func counted(_ count: Int, _ singular: String, _ plural: String) -> String? {
        count == 0 ? nil : "\(count) \(count == 1 ? singular : plural)"
    }

    /// What a header holds besides trailers: "2 versions", "2 seasons · 12 episodes", "3 others". Empty
    /// for a video and for a movie that is just its one file.
    public var contentsSummary: String {
        guard isHeader else { return "" }
        let main = count(.main)
        let others = videos.count - main - count(.trailer) - count(.trailerCandidate)
        var parts: [String?]
        switch kind {
        case .show:
            let seasons = children.count { $0.isHeader && $0.children.contains { $0.role == .main } }
            parts = [Self.counted(seasons, "season", "seasons"), Self.counted(main, "episode", "episodes")]
        case .movie:
            parts = [main > 1 ? "\(main) versions" : nil]
        case .folder, .file:
            parts = [Self.counted(main, "episode", "episodes")]
        }
        parts.append(Self.counted(others, "other", "others"))
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// A header's trailers in words, as tooltips give them: "Trailer", "2 trailers",
    /// "Trailer · 3 candidates", "1 candidate", and "No trailer" for a movie with neither. Empty for a video.
    public var trailerSummary: String {
        guard isHeader else { return "" }
        let trailers = count(.trailer)
        let parts = [
            trailers == 1 ? "Trailer" : Self.counted(trailers, "trailer", "trailers"),
            candidatesText,
        ].compactMap { $0 }
        if parts.isEmpty { return kind == .movie ? "No trailer" : "" }
        return parts.joined(separator: " · ")
    }

    /// What the Trailer column shows, as text. For a header: the dimensions of its trailer and the
    /// number of candidates, "1920×1080 · 3 candidates". For a trailer or a trailer candidate: that
    /// video's dimensions. For any other video, nothing.
    public var trailerColumnText: String {
        guard isHeader else {
            return role == .trailer || role == .trailerCandidate ? (file?.resolutionText ?? "") : ""
        }
        let parts = [trailerDimensions, candidatesText].compactMap { $0 }.filter { !$0.isEmpty }
        if parts.isEmpty { return hasTrailer ? "" : trailerSummary }
        return parts.joined(separator: " · ")
    }

    /// For a header with a trailer: the dimensions of its one trailer, "1920×1080" (empty while they
    /// are not known), or "2 trailers" if it has several. `nil` for a header with no trailer.
    public var trailerDimensions: String? {
        guard isHeader else { return nil }
        let trailers = videos.filter { $0.role == .trailer }
        switch trailers.count {
        case 0: return nil
        case 1: return trailers[0].file?.resolutionText ?? ""
        default: return "\(trailers.count) trailers"
        }
    }

    /// The part of a header's trailer summary about its trailer candidates: "3 candidates"; `nil` if it has none.
    public var candidatesText: String? {
        isHeader ? Self.counted(count(.trailerCandidate), "candidate", "candidates") : nil
    }

    /// A trailer narrower than this many pixels is flagged in the grid.
    public static let minimumTrailerWidth = 1000

    /// True for a trailer or trailer candidate known to be less than `minimumTrailerWidth` pixels wide.
    public var isLowResolutionTrailer: Bool {
        guard role == .trailer || role == .trailerCandidate, let width = file?.details?.video?.width else { return false }
        return width < Self.minimumTrailerWidth
    }

    /// The header's trailers and trailer candidates that are flagged as low resolution.
    public var lowResolutionTrailers: [LibraryRow] {
        isHeader ? videos.filter(\.isLowResolutionTrailer) : []
    }

    /// True when the header holds a video named as its trailer.
    public var hasTrailer: Bool { isHeader && count(.trailer) > 0 }

    /// True for a movie that holds a trailer or a trailer candidate: what "Has trailers" keeps.
    public var isMovieWithTrailers: Bool {
        kind == .movie && count(.trailer) + count(.trailerCandidate) > 0
    }

    // Sort keys for the grid's columns. A header sorts by its folder's totals, and a movie with a
    // single version by that version's title, resolution and audio.
    /// Videos, then headers with no trailer, with candidates only, and with a trailer.
    public var trailerSortKey: Int {
        isHeader ? count(.trailer) * 1000 + count(.trailerCandidate) : -1
    }
    public var fileSize: Int64 { file?.fileSize ?? children.reduce(0) { $0 + $1.fileSize } }
    public var segmentTitle: String { detailFile?.segmentTitle ?? "" }
    public var audioSummary: String { detailFile?.audioSummary ?? "" }
    public var resolutionPixels: Int { detailFile?.resolutionPixels ?? children.map(\.resolutionPixels).max() ?? 0 }

    static func video(_ file: MKVFile, role: VideoRole?, label: String?) -> LibraryRow {
        LibraryRow(
            id: file.id, kind: .file, name: file.filename, relativePath: file.relativePath,
            file: file, folderURL: nil, role: role, roleLabel: label, children: []
        )
    }

    static func header(_ kind: Kind, folder: URL, relativePath: String, children: [LibraryRow]) -> LibraryRow {
        LibraryRow(
            id: "folder:" + folder.path, kind: kind, name: folder.lastPathComponent,
            relativePath: relativePath.isEmpty ? folder.lastPathComponent : relativePath,
            file: nil, folderURL: folder, role: nil, roleLabel: nil, children: children
        )
    }
}

/// Groups videos the way tinyMediaManager lays out a Jellyfin library.
///
/// - A folder with `tvshow.nfo` is a show; its subfolders (seasons, `trailers`…) become headers inside it.
/// - A folder holding a video with a same-named NFO is a movie; every video in and below it belongs to it.
/// - Everything else stays an ordinary top-level row.
public enum LibraryGrouping {
    public static func rows(for files: [MKVFile], tvShowFolders: Set<String> = []) -> [LibraryRow] {
        let placed = files.map { file in
            (file: file, folder: file.relativePath.split(separator: "/").dropLast().map(String.init))
        }
        let movieFolders = Set(
            placed.filter { $0.file.hasNFO && !isNamedTrailer($0.file) }.map { $0.folder.joined(separator: "/") }
        )

        /// How many leading components of `folder` name the nearest enclosing folder in `candidates`.
        func enclosing(_ folder: [String], in candidates: Set<String>) -> Int? {
            guard !candidates.isEmpty else { return nil }
            return stride(from: folder.count, through: 0, by: -1).first {
                candidates.contains(folder.prefix($0).joined(separator: "/"))
            }
        }

        struct Entry {
            var kind: LibraryRow.Kind
            var folder: URL
            var relativePath: String
            var members: [(file: MKVFile, below: [String])] = []
        }
        var order: [String] = []
        var entries: [String: Entry] = [:]
        var loose: [String: LibraryRow] = [:]

        for (file, folder) in placed {
            let show = enclosing(folder, in: tvShowFolders)
            guard let depth = show ?? enclosing(folder, in: movieFolders) else {
                order.append(file.id)
                loose[file.id] = .video(file, role: nil, label: nil)
                continue
            }
            let relativePath = folder.prefix(depth).joined(separator: "/")
            let key = "folder:" + relativePath
            if entries[key] == nil {
                var url = file.url.deletingLastPathComponent()
                for _ in depth..<folder.count { url.deleteLastPathComponent() }
                order.append(key)
                entries[key] = Entry(kind: show != nil ? .show : .movie, folder: url, relativePath: relativePath)
            }
            entries[key]?.members.append((file, Array(folder.dropFirst(depth))))
        }

        return order.compactMap { key in
            if let row = loose[key] { return row }
            guard let entry = entries[key] else { return nil }
            let children = entry.kind == .show
                ? showChildren(entry.members, folder: entry.folder, relativePath: entry.relativePath)
                : movieChildren(entry.members)
            return .header(entry.kind, folder: entry.folder, relativePath: entry.relativePath, children: children)
        }
    }

    private static func isNamedTrailer(_ file: MKVFile) -> Bool {
        let stem = file.url.deletingPathExtension().lastPathComponent.lowercased()
        return stem == "trailer" || stem.hasSuffix("-trailer")
    }

    static func isTrailersFolder(_ name: String) -> Bool {
        ["trailers", "trailer"].contains(name.lowercased())
    }

    /// The role of a video `below` (subfolders under) its movie or show folder.
    private static func role(of file: MKVFile, below: [String]) -> VideoRole? {
        if let subfolder = below.first, !isTrailersFolder(subfolder) {
            return .other(folder: subfolder)
        }
        if isNamedTrailer(file) { return .trailer }
        if file.hasNFO, below.isEmpty { return .main }
        return .trailerCandidate
    }

    private static func sorted(_ rows: [LibraryRow]) -> [LibraryRow] {
        rows.sorted { first, second in
            // A video with no role (no NFO, in a season folder) comes after the episodes.
            let ranks = (first.role?.rank ?? 1, second.role?.rank ?? 1)
            if ranks.0 != ranks.1 { return ranks.0 < ranks.1 }
            return first.relativePath.localizedStandardCompare(second.relativePath) == .orderedAscending
        }
    }

    /// A movie's videos in one list: versions, then trailers, candidates, and videos from other subfolders.
    private static func movieChildren(_ members: [(file: MKVFile, below: [String])]) -> [LibraryRow] {
        let roles = members.map { role(of: $0.file, below: $0.below) }
        let versions = roles.count { $0 == .main }
        return sorted(zip(members, roles).map { member, role in
            let label: String? = switch role {
            case .main: versions > 1 ? "Version" : "Movie"
            case .trailer: "Trailer"
            case .trailerCandidate: "Trailer candidate"
            case .other(let folder): folder
            case nil: nil
            }
            return .video(member.file, role: role, label: label)
        })
    }

    /// A show's season (and other) folders as headers, followed by the videos lying in the show folder itself.
    private static func showChildren(
        _ members: [(file: MKVFile, below: [String])], folder: URL, relativePath: String
    ) -> [LibraryRow] {
        func video(_ file: MKVFile, inTrailers: Bool, inSubfolder: Bool) -> LibraryRow {
            if isNamedTrailer(file) { return .video(file, role: .trailer, label: "Trailer") }
            if file.hasNFO, !inTrailers { return .video(file, role: .main, label: "Episode") }
            // A video in a season folder with no NFO is just listed; only loose ones are trailer candidates.
            if inSubfolder, !inTrailers { return .video(file, role: nil, label: nil) }
            return .video(file, role: .trailerCandidate, label: "Trailer candidate")
        }

        var subfolderOrder: [String] = []
        var subfolders: [String: [LibraryRow]] = [:]
        var direct: [LibraryRow] = []
        for (file, below) in members {
            guard let subfolder = below.first else {
                direct.append(video(file, inTrailers: false, inSubfolder: false))
                continue
            }
            if subfolders[subfolder] == nil { subfolderOrder.append(subfolder) }
            subfolders[subfolder, default: []].append(
                video(file, inTrailers: isTrailersFolder(subfolder), inSubfolder: true)
            )
        }
        let headers = subfolderOrder
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { name in
                LibraryRow.header(
                    .folder, folder: folder.appendingPathComponent(name, isDirectory: true),
                    relativePath: relativePath.isEmpty ? name : relativePath + "/" + name,
                    children: sorted(subfolders[name] ?? [])
                )
            }
        return headers + sorted(direct)
    }
}
