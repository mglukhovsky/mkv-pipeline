import Foundation

/// How a file that is no longer wanted leaves its folder.
public struct FileDisposal: Sendable {
    public enum Outcome: Sendable, Equatable {
        case trashed, deleted
    }

    private let trash: @Sendable (URL) throws -> Void
    private let delete: @Sendable (URL) throws -> Void

    public init(trash: @escaping @Sendable (URL) throws -> Void, delete: @escaping @Sendable (URL) throws -> Void) {
        self.trash = trash
        self.delete = delete
    }

    /// Moves the file to the Trash. Only where the system reports that the file's volume has no
    /// Trash is it deleted outright; any other failure leaves the file where it is.
    public func remove(_ file: URL) throws -> Outcome {
        do {
            try trash(file)
            return .trashed
        } catch let error as CocoaError where error.code == .featureUnsupported {
            try delete(file)
            return .deleted
        }
    }

    public static let system = FileDisposal(
        trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        delete: { try FileManager.default.removeItem(at: $0) }
    )
}

/// What choosing a trailer candidate will do, worked out from the movie's folder as it is on disk.
public struct TrailerSelectionPlan: Sendable, Equatable {
    public let movieFolder: URL
    public let candidate: URL
    /// `trailer.mkv` in the movie's folder: where the candidate goes.
    public let destination: URL
    /// Trailers the movie already has, which the candidate replaces.
    public let currentTrailers: [URL]
    /// The movie's other trailer candidates.
    public let otherCandidates: [URL]
    /// Trailers and candidates that stay because an NFO of the same name sits beside them.
    public let kept: [URL]

    /// Every file the plan removes.
    public var removals: [URL] { currentTrailers + otherCandidates }
}

public enum TrailerSelectionError: LocalizedError, Equatable {
    case notAMovie
    case notACandidate
    case destinationKept
    case destinationTaken
    case candidateGone
    case couldNotReplace(String)
    case couldNotMove(String, trailerAlreadyRemoved: Bool)

    public var errorDescription: String? {
        switch self {
        case .notAMovie:
            "The folder no longer holds a movie: there is no video with an NFO of the same name in it."
        case .notACandidate:
            "The file is no longer a trailer candidate of this movie."
        case .destinationKept:
            "The movie's trailer.mkv has an NFO beside it, and a video with an NFO is never removed."
        case .destinationTaken:
            "Something other than a trailer is in the way at trailer.mkv."
        case .candidateGone:
            "The file is no longer there."
        case .couldNotReplace(let reason):
            "The current trailer could not be removed, so nothing was changed. \(reason)"
        case .couldNotMove(let reason, let trailerAlreadyRemoved):
            "The file could not be moved to trailer.mkv. \(reason)"
                + (trailerAlreadyRemoved ? " The previous trailer had already been removed; look for it in the Trash." : "")
        }
    }
}

public struct TrailerSelectionResult: Sendable, Equatable {
    public struct Failure: Sendable, Equatable {
        public let file: URL
        public let reason: String
    }

    /// The new `trailer.mkv`.
    public var trailer: URL
    public var trashed: [URL] = []
    /// Removed outright, on a volume with no Trash.
    public var deleted: [URL] = []
    public var failures: [Failure] = []
    public var removedFolders: [URL] = []
}

/// Makes one of a movie's trailer candidates its trailer: the file becomes `trailer.mkv` in the
/// movie's folder, and the trailers and other candidates it supersedes are removed.
///
/// Nothing outside the movie's folder is touched, and within it only `.mkv` files that lie in the
/// folder itself or in its `trailers` folder and have no NFO beside them — never a version of the movie.
public enum TrailerSelection {
    public static let trailerName = "trailer.mkv"

    /// Reads the movie's folder afresh and works out what choosing `candidate` would do.
    public static func plan(choosing candidate: URL, inMovieFolder folder: URL) throws -> TrailerSelectionPlan {
        let folder = folder.standardizedFileURL
        let scanned = try MKVScanner.scanLibrary(root: folder, recursive: true)
        let rows = LibraryGrouping.rows(
            for: scanned.files.map {
                MKVFile(url: $0.url, relativePath: $0.relativePath, fileSize: $0.fileSize, hasNFO: $0.hasNFO)
            },
            tvShowFolders: scanned.tvShowFolders
        )
        // A movie in a subfolder is a row of its own, so its videos are not among this one's.
        guard let movie = rows.first(where: { $0.kind == .movie && $0.folderURL?.standardizedFileURL.path == folder.path }) else {
            throw TrailerSelectionError.notAMovie
        }
        let videos = movie.children.compactMap { row in row.file.map { (file: $0, role: row.role) } }
        let candidates = videos.filter { $0.role == .trailerCandidate }.map(\.file)
        let trailers = videos.filter { $0.role == .trailer }.map(\.file)
        guard let chosen = candidates.first(where: { $0.url.standardizedFileURL.path == candidate.standardizedFileURL.path }) else {
            throw TrailerSelectionError.notACandidate
        }
        let others = candidates.filter { $0.id != chosen.id }

        let destination = folder.appendingPathComponent(trailerName)
        if FileManager.default.fileExists(atPath: destination.path) {
            guard let occupant = trailers.first(where: { isSameFile($0.url, destination) }) else {
                throw TrailerSelectionError.destinationTaken
            }
            if occupant.hasNFO { throw TrailerSelectionError.destinationKept }
        }
        return TrailerSelectionPlan(
            movieFolder: folder, candidate: chosen.url, destination: destination,
            currentTrailers: trailers.filter { !$0.hasNFO }.map(\.url),
            otherCandidates: others.filter { !$0.hasNFO }.map(\.url),
            kept: (trailers + others).filter(\.hasNFO).map(\.url)
        )
    }

    /// Carries the plan out. Every file is checked again just before it is removed, so a plan that
    /// has gone stale removes less, never more.
    public static func perform(
        _ plan: TrailerSelectionPlan, disposal: FileDisposal = .system
    ) throws -> TrailerSelectionResult {
        guard isOrdinaryFile(plan.candidate), isWithin(plan.candidate, folder: plan.movieFolder) else {
            throw TrailerSelectionError.candidateGone
        }
        var result = TrailerSelectionResult(trailer: plan.destination)
        var remaining = plan.removals.filter { $0.standardizedFileURL.path != plan.candidate.standardizedFileURL.path }

        func remove(_ file: URL) throws {
            if let reason = refusal(toRemove: file, from: plan.movieFolder) {
                throw TrailerSelectionError.couldNotReplace(reason)
            }
            switch try disposal.remove(file) {
            case .trashed: result.trashed.append(file)
            case .deleted: result.deleted.append(file)
            }
        }

        // The name is freed first: the move below never overwrites.
        if FileManager.default.fileExists(atPath: plan.destination.path) {
            guard let index = remaining.firstIndex(where: { $0.path == plan.destination.path })
                ?? remaining.firstIndex(where: { isSameFile($0, plan.destination) })
            else { throw TrailerSelectionError.destinationTaken }
            let occupant = remaining.remove(at: index)
            do {
                try remove(occupant)
            } catch let error as TrailerSelectionError {
                throw error
            } catch {
                throw TrailerSelectionError.couldNotReplace(error.localizedDescription)
            }
        }

        // Whatever now bears the trailer's name is, from here on, the new trailer.
        remaining.removeAll { isSameFile($0, plan.destination) }

        do {
            try FileManager.default.moveItem(at: plan.candidate, to: plan.destination)
        } catch {
            throw TrailerSelectionError.couldNotMove(
                error.localizedDescription, trailerAlreadyRemoved: !(result.trashed + result.deleted).isEmpty
            )
        }

        for file in remaining {
            do {
                try remove(file)
            } catch TrailerSelectionError.couldNotReplace(let reason) {
                result.failures.append(.init(file: file, reason: reason))
            } catch {
                result.failures.append(.init(file: file, reason: error.localizedDescription))
            }
        }

        result.removedFolders = removeEmptyTrailersFolders(in: plan.movieFolder)
        return result
    }

    /// Why `file` must not be removed, or `nil` if it may be.
    static func refusal(toRemove file: URL, from folder: URL) -> String? {
        guard isWithin(file, folder: folder) else {
            return "It is not in the movie's folder or its trailers folder."
        }
        guard isOrdinaryFile(file) else { return "It is not an ordinary file, or is no longer there." }
        guard file.pathExtension.lowercased() == "mkv" else { return "It is not an MKV file." }
        guard NFOFile.url(for: file) == nil else { return "It has an NFO beside it." }
        return nil
    }

    /// True for a file directly in `folder` or anywhere in its `trailers` folder, going by where the
    /// paths really lead once symbolic links are followed.
    static func isWithin(_ file: URL, folder: URL) -> Bool {
        let folderPath = folder.resolvingSymlinksInPath().pathComponents
        let filePath = file.resolvingSymlinksInPath().pathComponents
        guard filePath.count > folderPath.count, Array(filePath.prefix(folderPath.count)) == folderPath else { return false }
        let below = filePath.dropFirst(folderPath.count).dropLast()
        return below.isEmpty || LibraryGrouping.isTrailersFolder(below[below.startIndex])
    }

    /// A regular file itself, not a link to one or a folder.
    private static func isOrdinaryFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// True for two names of one file in one folder, which on most Mac volumes may differ in case.
    private static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        first.deletingLastPathComponent().standardizedFileURL.path == second.deletingLastPathComponent().standardizedFileURL.path
            && first.lastPathComponent.lowercased() == second.lastPathComponent.lowercased()
    }

    /// Removes the movie's `trailers` folder if nothing is left in it but dotfiles, such as Finder's
    /// `.DS_Store` or the `._name` files macOS leaves on other file systems. Those go with it. A
    /// hidden folder is not a dotfile: it, like any visible file, keeps the trailers folder in place.
    private static func removeEmptyTrailersFolders(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter(LibraryGrouping.isTrailersFolder).compactMap { name in
            let trailers = folder.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            guard lstat(trailers.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                  let contents = try? FileManager.default.contentsOfDirectory(atPath: trailers.path)
            else { return nil }
            let dotfiles = contents.map { trailers.appendingPathComponent($0) }
            // Everything is checked before anything is deleted.
            guard dotfiles.allSatisfy(isDotfile) else { return nil }
            for dotfile in dotfiles { unlink(dotfile.path) }
            // Fails, leaving the folder, if it turns out not to be empty after all.
            return rmdir(trailers.path) == 0 ? trailers : nil
        }
    }

    /// A file, or a link, whose name starts with a dot.
    private static func isDotfile(_ url: URL) -> Bool {
        var info = stat()
        guard url.lastPathComponent.hasPrefix("."), lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG || (info.st_mode & S_IFMT) == S_IFLNK
    }
}
