import AppKit
import MKVPipelineCore
import Observation

struct AlertInfo: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// A movie's folder on its way to a library, waiting its turn or in flight.
@MainActor @Observable
final class ArchiveJob {
    let movieName: String
    let library: ArchiveLibrary
    /// The movie's videos, which nothing else may touch until the move is over.
    let fileIDs: Set<MKVFile.ID>
    var fraction: Double = 0
    /// True once this movie's move has started; movies archived together are moved one at a time.
    var isActive = false
    @ObservationIgnored let cancellation = CancellationFlag()

    init(movieName: String, library: ArchiveLibrary, fileIDs: Set<MKVFile.ID>) {
        self.movieName = movieName
        self.library = library
        self.fileIDs = fileIDs
    }
}

/// A cancel request that the thread doing a move can check.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// The movies an open Archive dialog is asking about.
struct ArchiveRequest: Identifiable {
    let id = UUID()
    let movies: [LibraryRow]
}

/// A folder picked to become an archive library, waiting for its name.
struct LibraryDraft: Identifiable {
    let id = UUID()
    let folder: URL
}

/// What is being written into a file's headers.
enum TitleWrite: Hashable {
    case segmentTitle
    /// The audio track's `AudioTrack.id`.
    case audioTrack(Int)
}

/// Something the app is busy with, for the status bar.
struct Activity: Identifiable, Equatable {
    let id: String
    var summary: String
    /// 0…1, or `nil` when there is no way to tell how far along it is.
    var fraction: Double?
}

@MainActor @Observable
final class AppModel {
    private enum Key {
        static let mkvFolder = "mkvFolderPath"
        static let recursive = "scanRecursively"
        static let hasTrailers = "showOnlyMoviesWithTrailers"
        /// The single archive folder of earlier versions, read once to turn it into libraries.
        static let archiveFolder = "archiveFolderPath"
        static let archiveLibraries = "archiveLibraries"
        static let logPlacement = "logPlacement"
        static let savedSearches = "savedSearches"
    }

    // MARK: Settings

    var mkvFolder: URL? {
        didSet {
            guard mkvFolder != oldValue else { return }
            defaults.set(mkvFolder?.path, forKey: Key.mkvFolder)
            log(mkvFolder.map { "MKV folder set to \($0.path)" } ?? "MKV folder cleared")
            selection = []
            files = []
            rescan()
        }
    }

    var isRecursive: Bool {
        didSet {
            guard isRecursive != oldValue else { return }
            defaults.set(isRecursive, forKey: Key.recursive)
            rescan()
        }
    }
    /// "Has trailers": lists only the movies that hold a trailer or a trailer candidate.
    var showsOnlyMoviesWithTrailers: Bool {
        didSet {
            guard showsOnlyMoviesWithTrailers != oldValue else { return }
            defaults.set(showsOnlyMoviesWithTrailers, forKey: Key.hasTrailers)
            refreshVisibleFiles()
        }
    }

    /// Where movies can be archived to. Kept between launches.
    private(set) var archiveLibraries: [ArchiveLibrary] {
        didSet {
            guard archiveLibraries != oldValue else { return }
            saveArchiveLibraries()
            // Libraries are excluded from the listing, so the set of files may change.
            rescan()
        }
    }

    private(set) var savedSearches: [String] {
        didSet { defaults.set(savedSearches, forKey: Key.savedSearches) }
    }

    // MARK: Search

    var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            applySearch()
        }
    }
    /// Set while `searchText` is not a valid regular expression; the last valid filter stays in effect.
    private(set) var searchError: String?
    /// Incremented to ask the search field to take keyboard focus.
    private(set) var searchFocusRequests = 0

    // MARK: Files

    private(set) var files: [MKVFile] = [] {
        didSet { refreshVisibleFiles() }
    }
    /// `files` after filtering, grouped into movies and shows where the folder is laid out that way, and
    /// sorted: what the grid shows.
    private(set) var visibleRows: [LibraryRow] = []
    /// Every video in `visibleRows`, in display order.
    private(set) var visibleFiles: [MKVFile] = []
    /// Movies that have a trailer, whether or not the filter is showing it.
    @ObservationIgnored private var moviesWithTrailer: Set<LibraryRow.ID> = []
    /// Headers (movies, shows, seasons) that are open in the grid.
    var expandedRows: Set<LibraryRow.ID> = []

    var sortOrder = [KeyPathComparator(\LibraryRow.name, comparator: .localizedStandard)] {
        didSet { refreshVisibleFiles() }
    }

    /// IDs of the selected rows: videos and, in a grouped folder, headers.
    var selection: Set<LibraryRow.ID> = [] {
        didSet {
            guard selection != oldValue else { return }
            schedulePreviewUpdate()
        }
    }

    private(set) var isScanning = false
    /// Progress of the current pass over files whose media info is still to be read.
    private(set) var mediaLoad: (completed: Int, total: Int, latest: String?)?
    private(set) var scanError: String?
    /// Movies being archived or waiting to be, by their row's ID.
    private(set) var archiveJobs: [LibraryRow.ID: ArchiveJob] = [:]
    /// Movies archived and movies queued since the archive queue was last empty.
    private var archiveProgress = (completed: 0, total: 0)
    /// Files whose segment title or a track name is being written right now, and which of the two.
    private(set) var titleWrites: [MKVFile.ID: TitleWrite] = [:]

    /// The movie whose trailer is being set right now, and the files that are being moved or removed for it.
    private(set) var trailerChange: (movieName: String, files: Set<MKVFile.ID>)?

    /// Movies whose Archive dialog is showing.
    var archiveRequest: ArchiveRequest?
    /// The folder being added as an archive library, while its name is asked for.
    var libraryDraft: LibraryDraft?
    /// The choice of trailer whose confirmation is showing.
    var trailerRequest: TrailerRequest?
    var alert: AlertInfo? {
        didSet {
            // Whatever is put before the user as a problem is also kept in the log.
            if let alert, alert.id != oldValue?.id { log("\(alert.title). \(alert.message)", .error) }
        }
    }

    /// What has been done in this session, oldest first. It is not kept between launches.
    private(set) var logEntries: [LogEntry] = []
    var isLogVisible = false {
        didSet { logWindow.setShown(isLogVisible && logPlacement == .window, model: self) }
    }
    /// Whether the log shows as a pane in the main window or in a window of its own.
    var logPlacement: LogPlacement {
        didSet {
            guard logPlacement != oldValue else { return }
            defaults.set(logPlacement.rawValue, forKey: Key.logPlacement)
            logWindow.setShown(isLogVisible && logPlacement == .window, model: self)
        }
    }
    @ObservationIgnored let logWindow = LogWindowController()
    /// The keyboard-shortcut list, shown over the preview when it is open and over the main window otherwise.
    var isShowingShortcuts = false

    let preview = PreviewController()
    /// How superseded trailers leave their folder; replaced in tests, which must not fill the Trash.
    @ObservationIgnored var trailerDisposal = FileDisposal.system
    /// How NFO files are handed to their editor; replaced in tests, which must not launch one.
    @ObservationIgnored var openNFOFiles: @MainActor ([URL], @escaping @MainActor (String) -> Void) -> Void = NFOEditor.open

    @ObservationIgnored private let defaults: UserDefaults
    /// Media details kept between launches, and where they are saved; `nil` keeps nothing.
    @ObservationIgnored private var mediaCache = MediaCache()
    @ObservationIgnored private let mediaCacheFile: URL?
    /// Set by Refresh: the next listing reads every file itself instead of trusting the cache.
    @ObservationIgnored private var ignoresMediaCacheOnce = false
    @ObservationIgnored private var mediaCacheWrite: Task<Void, Never>?
    @ObservationIgnored private var activeFilter: SearchFilter?
    @ObservationIgnored private var tvShowFolders: Set<String> = []
    /// Files handed to MKVToolNix's header editor, which may change them at any time from then on.
    @ObservationIgnored private var filesOpenedInEditor: Set<MKVFile.ID> = []
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var keyMonitor: Any?

    /// - Parameter mediaCacheFile: Where media details are kept between launches. Only the app
    ///   itself passes its real location; without one nothing is read from or written to disk.
    init(defaults: UserDefaults = .standard, mediaCacheFile: URL? = nil) {
        self.defaults = defaults
        self.mediaCacheFile = mediaCacheFile
        if let mediaCacheFile { mediaCache = MediaCache.load(from: mediaCacheFile) }
        mkvFolder = defaults.string(forKey: Key.mkvFolder).map { URL(fileURLWithPath: $0, isDirectory: true) }
        isRecursive = defaults.bool(forKey: Key.recursive)
        showsOnlyMoviesWithTrailers = defaults.bool(forKey: Key.hasTrailers)
        logPlacement = defaults.string(forKey: Key.logPlacement).flatMap(LogPlacement.init(rawValue:)) ?? .pane
        if let saved = defaults.data(forKey: Key.archiveLibraries),
           let libraries = try? JSONDecoder().decode([ArchiveLibrary].self, from: saved) {
            archiveLibraries = libraries
        } else if let folder = defaults.string(forKey: Key.archiveFolder), !folder.isEmpty {
            // The three folders that used to be created inside the one archive folder.
            archiveLibraries = ["Movies", "Documentaries", "TV Shows"].map { name in
                ArchiveLibrary(name: name, path: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name).path)
            }
        } else {
            archiveLibraries = []
        }
        savedSearches = defaults.stringArray(forKey: Key.savedSearches) ?? []
        if defaults.data(forKey: Key.archiveLibraries) == nil, !archiveLibraries.isEmpty {
            saveArchiveLibraries()
            log("Turned the archive folder of earlier versions into the libraries Movies, Documentaries and TV Shows")
        }
        rescan()
    }

    // MARK: - Derived state

    /// The file the inspector and the preview follow: set only while exactly one row is selected.
    var selectedFile: MKVFile? {
        selection.count == 1 ? selectedFiles.first : nil
    }

    /// The movie, show or season header that is selected on its own.
    var selectedHeader: LibraryRow? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return header(withID: id)
    }

    /// Every selected file, in the order the grid shows them.
    var selectedFiles: [MKVFile] {
        files(for: selection)
    }

    /// The files that rows stand for: a video's own, and for the header of a movie with a single
    /// version, that version. Other headers stand for no file.
    func files(for ids: Set<LibraryRow.ID>) -> [MKVFile] {
        guard !ids.isEmpty else { return [] }
        var fileIDs = ids
        // Movies are always top-level rows.
        for row in visibleRows where ids.contains(row.id) {
            if let file = row.soleVersion { fileIDs.insert(file.id) }
        }
        return visibleFiles.filter { fileIDs.contains($0.id) }
    }

    /// Where a video is in the grid: its row, and the headers it sits under, outermost first.
    func placement(of file: MKVFile) -> (row: LibraryRow, headers: [LibraryRow])? {
        func find(in rows: [LibraryRow]) -> (row: LibraryRow, headers: [LibraryRow])? {
            for row in rows {
                if row.id == file.id { return (row, []) }
                if row.isHeader, let found = find(in: row.children) { return (found.row, [row] + found.headers) }
            }
            return nil
        }
        return find(in: visibleRows)
    }

    /// The movie that `file` is a trailer candidate of, if it is one.
    func movie(withCandidate file: MKVFile) -> LibraryRow? {
        guard let placement = placement(of: file), placement.row.role == .trailerCandidate,
              let movie = placement.headers.last, movie.kind == .movie else { return nil }
        return movie
    }

    func header(withID id: LibraryRow.ID) -> LibraryRow? {
        guard id.hasPrefix("folder:") else { return nil }
        return ancestry(of: id)?.last
    }

    /// The headers leading to a row, outermost first, ending with the row itself if it is a header.
    private func ancestry(of id: LibraryRow.ID) -> [LibraryRow]? {
        func find(in rows: [LibraryRow]) -> [LibraryRow]? {
            for row in rows {
                if row.id == id { return row.isHeader ? [row] : [] }
                if row.isHeader, let path = find(in: row.children) { return [row] + path }
            }
            return nil
        }
        return find(in: visibleRows)
    }

    /// The selected files that are not already being archived or written to.
    var modifiableSelection: [MKVFile] {
        selectedFiles.filter(canModify)
    }

    /// The movies that rows are, or are videos of, in the order the grid shows them.
    func movies(for ids: Set<LibraryRow.ID>) -> [LibraryRow] {
        guard !ids.isEmpty else { return [] }
        // Movies are always top-level rows.
        return visibleRows.filter { $0.kind == .movie && !ids.isDisjoint(with: $0.allIDs) }
    }

    /// The movies the selection is in: what Archive works on.
    var selectedMovies: [LibraryRow] {
        movies(for: selection)
    }

    /// True unless the movie, or one of its videos, is already being archived or written to.
    func canArchive(_ movie: LibraryRow) -> Bool {
        movie.kind == .movie && movie.folderURL != nil && archiveJobs[movie.id] == nil
            && videos(of: movie).allSatisfy { isIdle($0.id) }
    }

    /// A movie is archived only once its trailer has been chosen: it holds a video named as its trailer.
    func hasTrailer(_ movie: LibraryRow) -> Bool {
        moviesWithTrailer.contains(movie.id)
    }

    /// True when Archive has something to offer: a movie that is free to move and has its trailer.
    func canRequestArchive(_ movies: [LibraryRow]) -> Bool {
        movies.contains { canArchive($0) && hasTrailer($0) }
    }

    /// The archive job that has hold of this video, if its movie is being archived.
    func archiveJob(for file: MKVFile) -> ArchiveJob? {
        archiveJobs.values.first { $0.fileIDs.contains(file.id) }
    }

    /// Every listed video in the movie's folder, including any the filter is hiding.
    private func videos(of movie: LibraryRow) -> [MKVFile] {
        guard let folder = movie.folderURL else { return [] }
        let prefix = folder.path + "/"
        return files.filter { $0.url.path.hasPrefix(prefix) }
    }

    func file(withID id: MKVFile.ID) -> MKVFile? {
        files.first { $0.id == id }
    }

    /// What is in progress right now, in the order it should be reported.
    var activities: [Activity] {
        var activities: [Activity] = []
        if isScanning, let folder = mkvFolder {
            activities.append(Activity(
                id: "scan", summary: "Scanning “\(folder.lastPathComponent)” for MKV files", fraction: nil
            ))
        } else if let load = mediaLoad, load.total > 0 {
            var summary = "Reading media info: \(load.completed) of \(load.total) files"
            if let latest = load.latest { summary += " (\(latest))" }
            activities.append(Activity(
                id: "media", summary: summary, fraction: Double(load.completed) / Double(load.total)
            ))
        }
        for (id, write) in titleWrites.sorted(by: { $0.key < $1.key }) {
            let filename = "“\((id as NSString).lastPathComponent)”"
            activities.append(Activity(
                id: "title:\(id)",
                summary: write == .segmentTitle ? "Updating the title of \(filename)" : "Renaming an audio track of \(filename)",
                fraction: nil
            ))
        }
        if let trailerChange {
            activities.append(Activity(
                id: "trailer", summary: "Setting the trailer of “\(trailerChange.movieName)”", fraction: nil
            ))
        }
        if let job = archiveJobs.values.first(where: \.isActive) ?? archiveJobs.values.min(by: { $0.movieName < $1.movieName }) {
            let total = max(archiveProgress.total, 1)
            let destination = "“\(job.movieName)” to \(job.library.name)"
            let fraction = (Double(archiveProgress.completed) + job.fraction) / Double(total)
            activities.append(Activity(
                id: "archive",
                summary: total == 1
                    ? "Archiving \(destination)"
                    : "Archiving \(min(archiveProgress.completed + 1, total)) of \(total) movies: \(destination)",
                fraction: min(fraction, 1)
            ))
        }
        return activities
    }

    var pendingMediaCount: Int {
        files.count { $0.media == .pending }
    }

    /// Editing or archiving is held off while the file is already being archived or written to.
    func canModify(_ file: MKVFile) -> Bool {
        isIdle(file.id)
    }


    var canSaveCurrentSearch: Bool {
        !searchText.isEmpty && searchError == nil && !savedSearches.contains(searchText)
    }

    // MARK: - Folders

    func chooseMKVFolder() {
        if let url = chooseFolder(message: "Choose the folder that contains your MKV files", current: mkvFolder) {
            mkvFolder = url
        }
    }

    // MARK: - Archive libraries

    /// Asks for a folder to archive movies into, and then for the name to list it under.
    func chooseArchiveLibraryFolder() {
        let message = "Choose a folder to archive movies into. Each archived movie's folder is moved inside it."
        if let folder = chooseFolder(message: message, current: archiveLibraries.last?.url) {
            libraryDraft = LibraryDraft(folder: folder)
        }
    }

    /// Adds a library. An empty name falls back to the folder's own; a folder that is already a
    /// library is not added twice.
    func addArchiveLibrary(name: String, folder: URL) {
        let folder = folder.standardizedFileURL
        if let existing = archiveLibraries.first(where: { $0.url.standardizedFileURL.path == folder.path }) {
            alert = AlertInfo(
                title: "That folder is already an archive library",
                message: "\(folder.path) is listed as “\(existing.name)”."
            )
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let library = ArchiveLibrary(name: trimmed.isEmpty ? folder.lastPathComponent : trimmed, path: folder.path)
        archiveLibraries.append(library)
        log("Added the archive library “\(library.name)” (\(library.path))")
    }

    /// Takes a library off the list. Its folder and what is in it are left alone.
    func removeArchiveLibrary(_ library: ArchiveLibrary) {
        guard archiveLibraries.contains(library) else { return }
        archiveLibraries.removeAll { $0.id == library.id }
        log("Removed the archive library “\(library.name)” from the list (\(library.path))")
    }

    private func saveArchiveLibraries() {
        defaults.set(try? JSONEncoder().encode(archiveLibraries), forKey: Key.archiveLibraries)
    }

    // MARK: - Log

    func log(_ message: String, _ kind: LogEntry.Kind = .info) {
        logEntries.append(LogEntry(date: Date(), kind: kind, message: message))
    }

    func toggleLog() {
        isLogVisible.toggle()
    }

    /// Sets the MKV folder from a typed path. Returns false, leaving the setting alone, if it is not a folder.
    @discardableResult
    func setMKVFolder(path: String) -> Bool {
        guard let folder = folder(fromTypedPath: path) else { return false }
        mkvFolder = folder.url
        return true
    }

    private struct TypedFolder {
        /// `nil` when the field was emptied to clear the setting.
        var url: URL?
    }

    /// An empty path clears the setting; anything else must name an existing folder (`~` is expanded).
    private func folder(fromTypedPath text: String) -> TypedFolder? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return TypedFolder(url: nil) }
        let path = (trimmed as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            alert = AlertInfo(
                title: "“\(trimmed)” is not a folder",
                message: "Type the full path of an existing folder, or use Change… to pick one."
            )
            return nil
        }
        return TypedFolder(url: URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL)
    }

    private func chooseFolder(message: String, current: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = "Choose"
        panel.directoryURL = current
        return panel.runModal() == .OK ? panel.url?.standardizedFileURL : nil
    }

    // MARK: - Scanning

    /// Re-reads the folder and every file's media info, including files that look unchanged.
    func refreshMetadata() {
        log("Refreshing: reading the folder and every file's media info again")
        ignoresMediaCacheOnce = true
        files = files.map { file in
            var file = file
            file.media = .pending
            return file
        }
        rescan()
    }

    /// Called when the app comes to the front: picks up changes made elsewhere while it was not.
    func refreshAfterActivation() {
        rescan()
        // Whatever was edited in MKVToolNix is read again outright; a rescan alone would rely on
        // the file's size or modification date having visibly changed.
        reloadMedia(of: filesOpenedInEditor)
    }

    /// Reads these files' attributes and media info again and swaps them in. Unlike marking them
    /// pending, the rows and the inspector keep showing the old values until the new ones arrive.
    func reloadMedia(of ids: Set<MKVFile.ID>) {
        Task { [weak self] in
            await self?.reload(ids)
        }
    }

    private func reload(_ ids: Set<MKVFile.ID>) async {
        let urls = files.filter { ids.contains($0.id) }.map(\.url)
        guard !urls.isEmpty else { return }
        let fresh = await Task.detached(priority: .userInitiated) {
            urls.map { url -> FreshFile in
                // FileManager asks the file system each time; URL resource values can be cached.
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                return FreshFile(
                    id: url.path,
                    fileSize: (attributes?[.size] as? NSNumber)?.int64Value,
                    created: attributes?[.creationDate] as? Date,
                    modified: attributes?[.modificationDate] as? Date,
                    media: MediaInfoReader.read(url)
                )
            }
        }.value
        var updated = files
        for file in fresh {
            // A file that has vanished meanwhile is left for the next scan to remove.
            guard let index = updated.firstIndex(where: { $0.id == file.id }), let size = file.fileSize else { continue }
            updated[index].fileSize = size
            updated[index].created = file.created
            updated[index].modified = file.modified
            updated[index].media = file.media
        }
        files = updated
        remember(mediaOf: ids)
    }

    private struct FreshFile: Sendable {
        var id: MKVFile.ID
        var fileSize: Int64?
        var created: Date?
        var modified: Date?
        var media: MediaState
    }

    /// Re-reads the MKV folder. Files whose size and modification date are unchanged keep their media info.
    func rescan() {
        scanTask?.cancel()
        mediaLoad = nil
        guard let folder = mkvFolder else {
            files = []
            scanError = nil
            isScanning = false
            return
        }
        let recursive = isRecursive
        let excluded = archiveLibraries.map(\.url)
        isScanning = true
        scanTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> ScanOutcome in
                do {
                    return .found(try MKVScanner.scanLibrary(root: folder, recursive: recursive, excluding: excluded))
                } catch {
                    return .failed(error.localizedDescription)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.isScanning = false
            switch outcome {
            case .found(let scanned):
                self.scanError = nil
                self.tvShowFolders = scanned.tvShowFolders
                self.merge(scanned.files)
            case .failed(let message):
                if self.scanError != message { self.log("The MKV folder could not be read. \(message)", .error) }
                self.scanError = message
                self.tvShowFolders = []
                self.files = []
            }
            await self.loadPendingMedia()
        }
    }

    private enum ScanOutcome: Sendable {
        case found(ScannedLibrary)
        case failed(String)
    }

    private func merge(_ scanned: [ScannedFile]) {
        let existing = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Only a change is worth a line: the folder is read again every time the app comes to the front.
        let found = Set(scanned.map(\.url.path))
        let new = found.subtracting(existing.keys).count, gone = Set(existing.keys).subtracting(found).count
        if existing.isEmpty, !scanned.isEmpty {
            log("Found \(scanned.count) MKV \(scanned.count == 1 ? "file" : "files") in \(mkvFolder?.path ?? "the MKV folder")")
        } else if new + gone > 0 {
            log("The MKV folder has changed: \(new) new, \(gone) no longer there")
        }
        let usesCache = !ignoresMediaCacheOnce
        ignoresMediaCacheOnce = false
        var remembered = 0
        files = scanned.map { item in
            var file = MKVFile(
                url: item.url, relativePath: item.relativePath, fileSize: item.fileSize,
                created: item.created, modified: item.modified, hasNFO: item.hasNFO
            )
            if let known = existing[file.id], known.fileSize == item.fileSize, known.modified == item.modified {
                file.media = known.media
            } else if usesCache, let details = mediaCache.details(forPath: file.id, fileSize: item.fileSize, modified: item.modified) {
                // Read on an earlier occasion, and the file has not changed since.
                file.media = .loaded(details)
                remembered += 1
            }
            return file
        }
        if remembered > 0 {
            log("Media details of \(remembered) \(remembered == 1 ? "file" : "files") taken from the cache; unchanged files are not read again")
        }
        saveMediaCacheIfChanged()
    }

    /// Keeps the media details of these files for later launches.
    private func remember(mediaOf ids: Set<MKVFile.ID>) {
        guard mediaCacheFile != nil else { return }
        for file in files where ids.contains(file.id) {
            if let details = file.details {
                mediaCache.store(details, forPath: file.id, fileSize: file.fileSize, modified: file.modified)
            } else if file.media != .pending {
                // A file that can no longer be read has nothing worth keeping.
                mediaCache.remove(path: file.id)
            }
        }
        saveMediaCacheIfChanged()
    }

    private func saveMediaCacheIfChanged() {
        guard let mediaCacheFile, mediaCache.hasUnsavedChanges else { return }
        let snapshot = mediaCache
        // What is in memory is now what will be on disk.
        mediaCache.markSaved()
        let previous = mediaCacheWrite
        mediaCacheWrite = Task.detached(priority: .utility) {
            // One write at a time, in the order they were asked for.
            await previous?.value
            try? snapshot.save(to: mediaCacheFile)
        }
    }

    /// Waits until everything remembered so far is on disk.
    func finishSavingMediaCache() async {
        await mediaCacheWrite?.value
    }

    private func loadPendingMedia() async {
        let pending = files.filter { $0.media == .pending }.map(\.url)
        guard !pending.isEmpty else { return }
        mediaLoad = (0, pending.count, nil)
        let batchSize = 16
        for start in stride(from: 0, to: pending.count, by: batchSize) {
            let batch = pending[start..<min(start + batchSize, pending.count)]
            let results = await withTaskGroup(of: (String, MediaState).self) { group in
                for url in batch {
                    group.addTask { (url.path, MediaInfoReader.read(url)) }
                }
                var states: [String: MediaState] = [:]
                for await (id, state) in group {
                    states[id] = state
                    // A superseded pass must not report into the progress of the one that replaced it.
                    if !Task.isCancelled, let load = mediaLoad {
                        mediaLoad = (load.completed + 1, load.total, (id as NSString).lastPathComponent)
                    }
                }
                return states
            }
            if Task.isCancelled { return }
            // One assignment per batch: each one re-filters and re-sorts the grid.
            var updated = files
            for index in updated.indices {
                if let state = results[updated[index].id] { updated[index].media = state }
            }
            files = updated
            remember(mediaOf: Set(results.keys))
        }
        mediaLoad = nil
    }

    private func refreshVisibleFiles() {
        // Grouped before filtering, so a video keeps its movie and role when the filter hides its siblings.
        var rows = LibraryGrouping.rows(for: files, tvShowFolders: tvShowFolders)
        moviesWithTrailer = Set(rows.filter { $0.kind == .movie && $0.hasTrailer }.map(\.id))
        if showsOnlyMoviesWithTrailers {
            // Judged on everything the movie holds, before the search filter hides any of it.
            rows = rows.filter(\.isMovieWithTrailers)
        }
        if let activeFilter {
            rows = rows.compactMap { $0.filtered(activeFilter.matches) }
        }
        // The column sort orders the top level; inside a movie or show the videos keep their role order.
        visibleRows = rows.sorted(using: sortOrder)
        visibleFiles = visibleRows.flatMap(\.files)
        if !selection.isEmpty {
            // A row that is filtered out or gone does not stay selected.
            let stillVisible = selection.intersection(visibleRows.flatMap(\.allIDs))
            if stillVisible != selection { selection = stillVisible }
        }
    }

    // MARK: - Search

    private func applySearch() {
        if searchText.isEmpty {
            activeFilter = nil
            searchError = nil
        } else {
            do {
                activeFilter = try SearchFilter(pattern: searchText)
                searchError = nil
            } catch {
                searchError = "Not a valid regular expression"
            }
        }
        refreshVisibleFiles()
    }

    func saveCurrentSearch() {
        guard canSaveCurrentSearch else { return }
        savedSearches.append(searchText)
    }

    func removeSavedSearch(_ search: String) {
        savedSearches.removeAll { $0 == search }
    }

    func focusSearch() {
        searchFocusRequests += 1
    }

    // MARK: - Preview

    /// An explicit request to preview: opens the panel if needed and plays the file.
    func openPreview(for file: MKVFile? = nil) {
        if let file { selection = [file.id] }
        preview.open(model: self)
        // Supersedes the paused load that changing the selection has just scheduled.
        previewTask?.cancel()
        // With a header or several rows selected there is no one file to play; the panel keeps what it has.
        if let file = selectedFile {
            preview.show(file.url, autoplay: true)
        } else if selection.isEmpty {
            preview.show(nil, autoplay: false)
        }
    }

    func togglePreview() {
        if preview.isOpen {
            preview.close()
        } else {
            openPreview()
        }
    }

    /// Follows the selection, briefly debounced so arrowing through the list does not open every file
    /// on the way. The newly selected file carries on as the preview was: it plays if a video was
    /// playing, and otherwise waits, paused, on its first frame.
    private func schedulePreviewUpdate() {
        guard preview.isOpen else { return }
        previewTask?.cancel()
        // Selecting a header or extending the selection leaves the preview on the file it already has.
        guard selectedFile != nil || selection.isEmpty else { return }
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            let wasPlaying = self.preview.player?.isPlaying ?? false
            self.preview.show(self.selectedFile?.url, autoplay: wasPlaying)
        }
    }

    // MARK: - Expanding and collapsing

    /// Opens the given movies, shows or seasons, or closes them if all are open already. A video
    /// counts as the header it sits under.
    func toggleExpansion(of ids: Set<LibraryRow.ID>) {
        let headers = Set(ids.compactMap { id in
            // For a header the last entry is itself; for a video, its parent.
            ancestry(of: id)?.last?.id
        })
        guard !headers.isEmpty else { return }
        if headers.isSubset(of: expandedRows) {
            expandedRows.subtract(headers)
            selectVisibleRows()
        } else {
            expandedRows.formUnion(headers)
        }
    }

    /// Opens every movie, show and season, or closes them all if every one is open already.
    func toggleExpansionOfAllRows() {
        let headers = Set(visibleRows.flatMap(\.allIDs).filter { $0.hasPrefix("folder:") })
        guard !headers.isEmpty else { return }
        if headers.isSubset(of: expandedRows) {
            expandedRows.subtract(headers)
            selectVisibleRows()
        } else {
            expandedRows.formUnion(headers)
        }
    }

    /// Moves the selection off rows that a collapsed header now hides, onto that header.
    private func selectVisibleRows() {
        let visible = Set(selection.map { id -> LibraryRow.ID in
            guard let path = ancestry(of: id) else { return id }
            // Leaving out the row itself, the first header that is closed hides it.
            let above = path.last?.id == id ? path.dropLast() : path[...]
            return above.first { !expandedRows.contains($0.id) }?.id ?? id
        })
        if visible != selection { selection = visible }
    }

    // MARK: - Keyboard shortcuts

    /// Starts handling the single-key shortcuts in the main window and the preview.
    func installKeyboardShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit delivers key events on the main thread.
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { self?.handleKeyDown(event) ?? false }
            return handled ? nil : event
        }
    }

    /// Returns true if the key press was a shortcut and has been dealt with.
    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let window = event.window, takesShortcuts(window),
              // Typing in the filter or a path field is never a shortcut.
              !(window.firstResponder is NSText)
        else { return false }

        if event.charactersIgnoringModifiers == "\u{1B}" {
            if isShowingShortcuts {
                isShowingShortcuts = false
                return true
            }
            if preview.isFullScreen {
                preview.toggleFullScreen()
                return true
            }
            return false
        }
        guard let shortcut = AppShortcut.matching(
            characters: event.charactersIgnoringModifiers, specialKey: event.specialKey,
            shift: event.modifierFlags.contains(.shift)
        ) else { return false }
        // In the log's own window only its own key applies; the rest act on a selection that is not in view.
        if window === logWindow.window, shortcut != .toggleLog { return false }
        return perform(shortcut, isRepeat: event.isARepeat)
    }

    /// The main window and the preview, but not sheets, alerts or file dialogs.
    private func takesShortcuts(_ window: NSWindow) -> Bool {
        if window === preview.window || window === logWindow.window { return true }
        return !(window is NSPanel) && window.sheetParent == nil && window.attachedSheet == nil
    }

    private func perform(_ shortcut: AppShortcut, isRepeat: Bool) -> Bool {
        // Without the preview, playback keys keep their normal meaning.
        if shortcut.needsPreview && !preview.isOpen { return false }
        // Holding a key down repeats skips and volume steps, nothing else.
        let repeats = [.skipBack, .skipForward, .volumeUp, .volumeDown].contains(shortcut)
        if isRepeat && !repeats { return true }

        let player = preview.player
        switch shortcut {
        case .help: isShowingShortcuts.toggle()
        case .togglePreview: togglePreview()
        case .open: open(selectedFiles)
        case .editHeaders: editHeaders(modifiableSelection)
        case .editNFO: editNFO(selectedFiles)
        // As the button: it does nothing unless a trailer candidate is selected.
        case .selectTrailer: if let file = selectedFile { requestTrailerSelection(file) }
        case .archive: requestArchive(selectedMovies)
        case .toggleLog: toggleLog()
        case .toggleExpansion: toggleExpansion(of: selection)
        case .toggleExpansionOfAll: toggleExpansionOfAllRows()
        case .fullScreen: preview.toggleFullScreen()
        case .playPause: player?.togglePlayPause()
        case .slower: player?.stepRate(by: -1)
        case .faster: player?.stepRate(by: 1)
        case .skipBack: player?.skip(by: -60)
        case .skipForward: player?.skip(by: 60)
        case .volumeUp: player?.adjustVolume(by: 10)
        case .volumeDown: player?.adjustVolume(by: -10)
        }
        return true
    }

    // MARK: - Actions

    /// Opens the files in whatever application is set to open MKV files.
    func open(_ files: [MKVFile]) {
        let failed = files.filter { !NSWorkspace.shared.open($0.url) }
        guard let first = failed.first else { return }
        alert = AlertInfo(
            title: failed.count == 1
                ? "“\(first.filename)” could not be opened"
                : "\(failed.count) files could not be opened",
            message: "No application is set to open this kind of file, or the file is no longer there."
        )
    }

    func revealFolder(_ folder: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// Shows the files in Finder, selected in their folders.
    func revealInFinder(_ files: [MKVFile]) {
        guard !files.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url))
    }

    /// Opens the NFO beside each of these videos in the application set to open it. Videos that have
    /// none — trailers, and anything not laid out by tinyMediaManager — are passed over.
    func editNFO(_ files: [MKVFile]) {
        let videos = files.filter(\.hasNFO)
        guard !videos.isEmpty else { return }
        // Looked up now rather than remembered from the scan, for the name the file really has.
        let found = videos.map { (video: $0, nfo: NFOFile.url(for: $0.url)) }
        let missing = found.filter { $0.nfo == nil }.map(\.video)
        if let first = missing.first {
            alert = AlertInfo(
                title: missing.count == 1
                    ? "The NFO of “\(first.filename)” could not be found"
                    : "The NFO files of \(missing.count) videos could not be found",
                message: "It has been moved, renamed or deleted since the folder was last read."
            )
            rescan()
        }
        let nfoFiles = found.compactMap(\.nfo)
        guard !nfoFiles.isEmpty else { return }
        log("Opened for editing: \(nfoFiles.map(\.lastPathComponent).joined(separator: ", "))")
        openNFOFiles(nfoFiles) { [weak self] message in
            self?.alert = AlertInfo(title: "The NFO could not be opened", message: message)
        }
    }

    /// Opens the files in MKVToolNix's header editor, one tab each.
    func editHeaders(_ files: [MKVFile]) {
        let files = files.filter(canModify)
        guard !files.isEmpty else { return }
        guard let application = MKVToolNix.applicationURL else {
            alert = AlertInfo(
                title: "MKVToolNix was not found",
                message: "Install MKVToolNix (https://mkvtoolnix.download) in the Applications folder to edit MKV headers."
            )
            return
        }
        filesOpenedInEditor.formUnion(files.map(\.id))
        log("Opened in MKVToolNix's header editor: \(files.map(\.filename).joined(separator: ", "))")
        MKVToolNix.editHeaders(of: files.map(\.url), using: application) { [weak self] message in
            self?.alert = AlertInfo(title: "MKVToolNix could not be opened", message: message)
        }
    }

    /// Writes a new segment title into the file's headers; an empty title removes it.
    func setSegmentTitle(_ newTitle: String, for file: MKVFile) {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title != file.segmentTitle else { return }
        write(
            .segmentTitle, to: file,
            done: title.isEmpty
                ? "Removed the segment title of “\(file.filename)”"
                : "Set the segment title of “\(file.filename)” to “\(title)”",
            failureTitle: "The title of “\(file.filename)” could not be changed"
        ) { url, tool in
            try MKVPropEdit.setSegmentTitle(title, of: url, tool: tool)
        }
    }

    /// Writes a new name into one audio track's headers; an empty name removes it.
    func setName(_ newName: String, of track: AudioTrack, in file: MKVFile) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != (track.title ?? ""), let trackNumber = track.trackNumber else { return }
        write(
            .audioTrack(track.id), to: file,
            done: name.isEmpty
                ? "Removed the name of audio track \(track.id + 1) of “\(file.filename)”"
                : "Named audio track \(track.id + 1) of “\(file.filename)” “\(name)”",
            failureTitle: "The audio track of “\(file.filename)” could not be renamed"
        ) { url, tool in
            try MKVPropEdit.setTrackName(name, ofTrackNumber: trackNumber, in: url, tool: tool)
        }
    }

    private func write(
        _ write: TitleWrite, to file: MKVFile, done: String, failureTitle: String,
        using edit: @escaping @Sendable (_ file: URL, _ tool: URL) throws -> Void
    ) {
        guard canModify(file) else { return }
        guard let tool = MKVPropEdit.locateTool(mkvToolNixApp: MKVToolNix.applicationURL) else {
            alert = AlertInfo(
                title: "mkvpropedit was not found",
                message: "Install MKVToolNix (https://mkvtoolnix.download) in the Applications folder to change titles and track names."
            )
            return
        }
        let url = file.url
        let fileID = file.id
        titleWrites[fileID] = write
        Task { [weak self] in
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try edit(url, tool)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self else { return }
            // Read back from the file itself rather than assumed, so the row and inspector show what is
            // on disk. The file stays marked as being written until then, so the old text never reappears.
            await self.reload([fileID])
            self.titleWrites[fileID] = nil
            if let failure {
                self.alert = AlertInfo(title: failureTitle, message: failure)
            } else {
                self.log(done, .success)
            }
        }
    }

    // MARK: - Choosing a trailer

    /// True while nothing is moving, removing or writing to the file.
    private func isIdle(_ id: MKVFile.ID) -> Bool {
        titleWrites[id] == nil && !(trailerChange?.files.contains(id) ?? false)
            && !archiveJobs.values.contains { $0.fileIDs.contains(id) }
    }

    /// Works out what making this candidate its movie's trailer would do. If that removes any file it
    /// asks for confirmation first; if the candidate is only moved, it goes ahead.
    func requestTrailerSelection(_ file: MKVFile) {
        guard canModify(file), let movie = movie(withCandidate: file), let folder = movie.folderURL else { return }
        let candidate = file.url
        let movieName = movie.name
        Task { [weak self] in
            // From the folder as it is now, not from the list, which may be filtered or out of date.
            let plan = await Task.detached(priority: .userInitiated) {
                Result { try TrailerSelection.plan(choosing: candidate, inMovieFolder: folder) }
            }.value
            guard let self else { return }
            switch plan {
            case .success(let plan):
                let request = TrailerRequest(movieName: movieName, plan: plan)
                if plan.removals.isEmpty {
                    self.selectTrailer(request)
                } else {
                    self.trailerRequest = request
                }
            case .failure(let error):
                self.alert = AlertInfo(
                    title: "“\(candidate.lastPathComponent)” cannot be made the trailer", message: error.localizedDescription
                )
                self.rescan()
            }
        }
    }

    /// Carries out the choice: the candidate becomes the movie's `trailer.mkv`, and the trailers
    /// and candidates it supersedes are removed.
    func selectTrailer(_ request: TrailerRequest) {
        let plan = request.plan
        let involved = Set(([plan.candidate] + plan.removals).map(\.path))
        guard trailerChange == nil, involved.allSatisfy(isIdle) else {
            alert = AlertInfo(
                title: "The trailer of “\(request.movieName)” cannot be set yet",
                message: "One of the movie's files is still being archived or written to. Try again when that has finished."
            )
            return
        }
        trailerChange = (request.movieName, involved)
        let disposal = trailerDisposal
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try TrailerSelection.perform(plan, disposal: disposal) }
            }.value
            guard let self else { return }
            self.trailerChange = nil
            switch outcome {
            case .success(let result):
                self.show(result, of: plan)
                self.logTrailerChange(result, of: plan, movieName: request.movieName)
                if !result.failures.isEmpty {
                    self.alert = AlertInfo(
                        title: result.failures.count == 1
                            ? "The trailer was set, but a file could not be removed"
                            : "The trailer was set, but \(result.failures.count) files could not be removed",
                        message: result.failures.map { "\($0.file.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
                    )
                }
            case .failure(let error):
                self.alert = AlertInfo(
                    title: "The trailer of “\(request.movieName)” could not be set", message: error.localizedDescription
                )
            }
            // Then show what is really on disk.
            self.rescan()
        }
    }

    private func logTrailerChange(_ result: TrailerSelectionResult, of plan: TrailerSelectionPlan, movieName: String) {
        func name(_ file: URL) -> String {
            movieName + "/" + file.path.dropFirst(plan.movieFolder.path.count + 1)
        }
        log("Made \(name(plan.candidate)) the trailer of “\(movieName)”: it is now \(name(result.trailer))", .success)
        for file in result.trashed { log("Moved to the Trash: \(name(file))") }
        for file in result.deleted { log("Deleted, as the volume has no Trash: \(name(file))", .warning) }
        for folder in result.removedFolders { log("Removed the empty folder \(name(folder))") }
    }

    /// Updates the list for a trailer that has just been set, and selects it.
    private func show(_ result: TrailerSelectionResult, of plan: TrailerSelectionPlan) {
        let removed = Set((result.trashed + result.deleted).map(\.path))
        var updated = files.filter { !removed.contains($0.id) }
        if let index = updated.firstIndex(where: { $0.id == plan.candidate.path }) {
            let old = updated[index]
            // The same file under its new name, so its media info need not be read again.
            let depth = plan.candidate.pathComponents.count - plan.movieFolder.pathComponents.count
            let folder = old.relativePath.split(separator: "/").dropLast(depth).map(String.init)
            updated[index] = MKVFile(
                url: result.trailer, relativePath: (folder + [result.trailer.lastPathComponent]).joined(separator: "/"),
                fileSize: old.fileSize, created: old.created, modified: old.modified, hasNFO: false, media: old.media
            )
        }
        files = updated
        remember(mediaOf: [result.trailer.path])
        if visibleFiles.contains(where: { $0.id == result.trailer.path }) {
            selection = [result.trailer.path]
        }
    }

    /// Asks which library the movies should go to.
    func requestArchive(_ movies: [LibraryRow]) {
        let movies = movies.filter(canArchive)
        guard !movies.isEmpty else { return }
        let withoutTrailer = movies.filter { !hasTrailer($0) }
        if let first = withoutTrailer.first {
            let advice = "Choose one of its trailer candidates and use “Select trailer…” (T) first."
            alert = withoutTrailer.count == 1
                ? AlertInfo(
                    title: "“\(first.name)” has no trailer yet",
                    message: "A movie is archived only once its trailer has been selected. \(advice)"
                )
                : AlertInfo(
                    title: "\(withoutTrailer.count) of these movies have no trailer yet",
                    message: "A movie is archived only once its trailer has been selected: "
                        + withoutTrailer.map(\.name).joined(separator: ", ") + ". Nothing was archived."
                )
            return
        }
        guard !archiveLibraries.isEmpty else {
            alert = AlertInfo(
                title: "No archive library is set up",
                message: "Add one with “Archive libraries” in the top bar: a folder that archived movies are moved into."
            )
            return
        }
        archiveRequest = ArchiveRequest(movies: movies)
    }

    /// Moves each movie's folder, with everything in it, into the library's folder.
    func archive(_ movies: [LibraryRow], to library: ArchiveLibrary) {
        var queue: [(id: LibraryRow.ID, folder: URL, job: ArchiveJob)] = []
        for movie in movies where canArchive(movie) && hasTrailer(movie) {
            guard let folder = movie.folderURL else { continue }
            let job = ArchiveJob(movieName: movie.name, library: library, fileIDs: Set(videos(of: movie).map(\.id)))
            archiveJobs[movie.id] = job
            queue.append((movie.id, folder, job))
        }
        guard !queue.isEmpty else { return }
        archiveProgress.total += queue.count
        let destination = library.url

        Task { [weak self, queue] in
            var failures: [(name: String, reason: String)] = []
            // One at a time: moves to another volume would otherwise compete for the same disks.
            for (id, source, job) in queue {
                var outcome = ArchiveOutcome.cancelled
                if !job.cancellation.isCancelled {
                    job.isActive = true
                    self?.log("Archiving “\(job.movieName)” to “\(library.name)”: \(source.path) → \(destination.path)")
                    let cancellation = job.cancellation
                    outcome = await Task.detached(priority: .userInitiated) { () -> ArchiveOutcome in
                        do {
                            let moved = try FileMover.moveFolder(
                                source, intoDirectory: destination,
                                progress: { copied, total in
                                    let fraction = total > 0 ? Double(copied) / Double(total) : 1
                                    Task { @MainActor in job.fraction = fraction }
                                },
                                isCancelled: { cancellation.isCancelled }
                            )
                            return .moved(moved)
                        } catch FileMoveError.cancelled {
                            return .cancelled
                        } catch {
                            return .failed(error.localizedDescription)
                        }
                    }.value
                }
                guard let self else { return }
                self.finishArchive(of: id, job: job, outcome: outcome)
                if case .failed(let reason) = outcome {
                    failures.append((job.movieName, reason))
                }
            }
            self?.reportArchiveFailures(failures)
        }
    }

    func cancelArchive(of movies: [LibraryRow]) {
        for movie in movies {
            archiveJobs[movie.id]?.cancellation.cancel()
        }
    }

    private enum ArchiveOutcome: Sendable {
        case moved(URL)
        case cancelled
        case failed(String)
    }

    private func finishArchive(of movieID: LibraryRow.ID, job: ArchiveJob, outcome: ArchiveOutcome) {
        archiveJobs[movieID] = nil
        archiveProgress.completed += 1
        if archiveJobs.isEmpty { archiveProgress = (0, 0) }
        switch outcome {
        case .cancelled:
            log("Archiving “\(job.movieName)” was cancelled; it is where it was", .warning)
            return
        case .failed:
            // Reported with the others once the queue has run.
            return
        case .moved(let destination):
            log("Archived “\(job.movieName)” to \(destination.path)", .success)
        }

        let row = visibleRows.firstIndex { $0.id == movieID }
        let wasSelected = visibleRows.first { $0.id == movieID }.map { !selection.isDisjoint(with: $0.allIDs) } ?? false
        // Also takes the movie's rows out of the selection.
        files.removeAll { job.fileIDs.contains($0.id) }
        // Keep the pipeline moving: once everything selected has been archived, the row that took its place is selected.
        if wasSelected, selection.isEmpty, let row, !visibleRows.isEmpty {
            selection = [visibleRows[min(row, visibleRows.count - 1)].id]
        }
    }

    private func reportArchiveFailures(_ failures: [(name: String, reason: String)]) {
        guard let first = failures.first else { return }
        alert = failures.count == 1
            ? AlertInfo(title: "“\(first.name)” could not be archived", message: first.reason)
            : AlertInfo(
                title: "\(failures.count) movies could not be archived",
                message: failures.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
            )
        // A failed move can leave the source in either place; show what is really on disk.
        rescan()
    }
}
