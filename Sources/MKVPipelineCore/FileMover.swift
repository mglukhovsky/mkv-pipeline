import Foundation

public enum FileMoveError: LocalizedError, Equatable {
    case destinationExists(URL)
    case destinationMissing(URL)
    case notAFolder(URL)
    case destinationInsideSource(URL)
    case unsupportedItem(URL)
    case cancelled
    case verificationFailed(URL)
    case sourceNotRemoved(source: URL, destination: URL, reason: String)
    case system(operation: String, path: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .destinationExists(let url):
            "“\(url.lastPathComponent)” already exists in “\(url.deletingLastPathComponent().lastPathComponent)”."
        case .destinationMissing(let url):
            "The folder \(url.path) was not found. If it is on another drive, check that the drive is connected."
        case .notAFolder(let url):
            "“\(url.lastPathComponent)” is not a folder, or is no longer there."
        case .destinationInsideSource(let url):
            "“\(url.lastPathComponent)” cannot be moved into a folder that is inside it."
        case .unsupportedItem(let url):
            "“\(url.lastPathComponent)” is neither a file, a folder nor a link, and cannot be copied to another drive."
        case .cancelled:
            "The move was cancelled."
        case .verificationFailed(let url):
            "The copy of “\(url.lastPathComponent)” did not match the original, so the original was left in place."
        case .sourceNotRemoved(let source, let destination, let reason):
            "“\(source.lastPathComponent)” was copied to \(destination.path), but the original could not be removed: \(reason)"
        case .system(let operation, let path, let code):
            "Could not \(operation) \(path): \(String(cString: strerror(code)))"
        }
    }
}

/// Moves a folder and everything in it into another folder, without ever overwriting and without
/// leaving a half-copied folder under the final name.
public enum FileMover {
    public enum Strategy: Sendable {
        /// Rename in place when possible, copy across volumes otherwise.
        case automatic
        /// Always take the cross-volume path. Exists so that path can be tested on one volume.
        case copy
    }

    public typealias Progress = (_ bytesCopied: Int64, _ totalBytes: Int64) -> Void

    /// The item in `directory` whose name is `name` in any mix of upper and lower case, if there is one.
    public static func existingItem(named name: String, in directory: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.first { $0.lowercased() == name.lowercased() }.map { directory.appendingPathComponent($0) }
    }

    /// Moves `source`, a folder, into `directory`, keeping its name.
    ///
    /// `directory` must exist: it is never created, so a library on a drive that is not connected
    /// is an error rather than a new folder on the wrong disk. Nothing in it is ever replaced; a
    /// name already taken there, whatever its case, stops the move before anything is touched.
    @discardableResult
    public static func moveFolder(
        _ source: URL,
        intoDirectory directory: URL,
        strategy: Strategy = .automatic,
        progress: Progress = { _, _ in },
        isCancelled: () -> Bool = { false }
    ) throws -> URL {
        guard isFolder(source) else { throw FileMoveError.notAFolder(source) }
        guard isFolder(directory.resolvingSymlinksInPath()) else { throw FileMoveError.destinationMissing(directory) }
        let sourcePath = source.resolvingSymlinksInPath().pathComponents
        let directoryPath = directory.resolvingSymlinksInPath().pathComponents
        guard Array(directoryPath.prefix(sourcePath.count)) != sourcePath else {
            throw FileMoveError.destinationInsideSource(source)
        }
        if let existing = existingItem(named: source.lastPathComponent, in: directory) {
            throw FileMoveError.destinationExists(existing)
        }
        let destination = directory.appendingPathComponent(source.lastPathComponent, isDirectory: true)

        if strategy == .automatic {
            do {
                try renameExclusively(from: source, to: destination)
                return destination
            } catch FileMoveError.system(_, _, EXDEV) {
                // Different volume: fall through to copy.
            }
        }

        // Copied under a hidden name and only given the real one once it is complete.
        let partial = directory.appendingPathComponent(".\(source.lastPathComponent).mkvpipeline-partial", isDirectory: true)
        do {
            try copyTree(from: source, to: partial, progress: progress, isCancelled: isCancelled)
            try renameExclusively(from: partial, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }

        do {
            try FileManager.default.removeItem(at: source)
        } catch {
            throw FileMoveError.sourceNotRemoved(source: source, destination: destination, reason: error.localizedDescription)
        }
        return destination
    }

    /// A folder itself, not a link to one.
    private static func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Copies a folder, hidden files included, checking every file's size against its original.
    private static func copyTree(from source: URL, to partial: URL, progress: Progress, isCancelled: () -> Bool) throws {
        enum Kind { case folder, file, link }
        var items: [(path: [String], kind: Kind, size: Int64)] = []
        func url(_ path: [String], in root: URL) -> URL {
            path.reduce(root) { $0.appendingPathComponent($1) }
        }
        // Paths relative to the folder, hidden files included and links not followed. Sorted, so a
        // folder comes before what is in it.
        let subpaths: [String]
        do {
            subpaths = try FileManager.default.subpathsOfDirectory(atPath: source.path).sorted()
        } catch {
            throw FileMoveError.notAFolder(source)
        }
        for subpath in subpaths {
            let path = subpath.split(separator: "/").map(String.init)
            let item = url(path, in: source)
            var info = stat()
            guard lstat(item.path, &info) == 0 else {
                throw FileMoveError.system(operation: "read", path: item.path, code: errno)
            }
            let kind: Kind
            switch info.st_mode & S_IFMT {
            case S_IFDIR: kind = .folder
            case S_IFREG: kind = .file
            case S_IFLNK: kind = .link
            default: throw FileMoveError.unsupportedItem(item)
            }
            items.append((path, kind, kind == .file ? Int64(info.st_size) : 0))
        }
        let total = items.reduce(0) { $0 + $1.size }

        // A leftover partial can only be ours, from an interrupted earlier attempt.
        try? FileManager.default.removeItem(at: partial)
        guard mkdir(partial.path, 0o755) == 0 else {
            throw FileMoveError.system(operation: "write", path: partial.path, code: errno)
        }
        var done: Int64 = 0
        progress(0, total)
        for item in items {
            if isCancelled() { throw FileMoveError.cancelled }
            let original = url(item.path, in: source)
            let copy = url(item.path, in: partial)
            switch item.kind {
            case .folder:
                guard mkdir(copy.path, 0o755) == 0 else {
                    throw FileMoveError.system(operation: "write", path: copy.path, code: errno)
                }
            case .link:
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: original.path)
                try FileManager.default.createSymbolicLink(atPath: copy.path, withDestinationPath: target)
            case .file:
                try copyContents(
                    of: original, to: copy,
                    progress: { copied, _ in progress(done + copied, total) },
                    isCancelled: isCancelled
                )
                done += item.size
            }
        }
        progress(total, total)

        // Folders last and innermost first: filling a folder changes its dates.
        for item in ([(path: [String](), kind: Kind.folder, size: Int64(0))] + items).reversed() where item.kind == .folder {
            copyDates(from: url(item.path, in: source), to: url(item.path, in: partial))
        }
    }

    private static func copyDates(from source: URL, to copy: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: source.path) else { return }
        let dates = attributes.filter { $0.key == .creationDate || $0.key == .modificationDate }
        try? FileManager.default.setAttributes(dates, ofItemAtPath: copy.path)
    }

    private static func renameExclusively(from source: URL, to destination: URL) throws {
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case EEXIST:
            throw FileMoveError.destinationExists(destination)
        case ENOTSUP, EINVAL:
            // Volume without RENAME_EXCL support (e.g. some network shares).
            if FileManager.default.fileExists(atPath: destination.path) {
                throw FileMoveError.destinationExists(destination)
            }
            guard rename(source.path, destination.path) == 0 else {
                throw FileMoveError.system(operation: "move", path: source.path, code: errno)
            }
        default:
            throw FileMoveError.system(operation: "move", path: source.path, code: errno)
        }
    }

    private static func copyContents(
        of source: URL, to partial: URL, progress: Progress, isCancelled: () -> Bool
    ) throws {
        let input = open(source.path, O_RDONLY)
        guard input >= 0 else { throw FileMoveError.system(operation: "read", path: source.path, code: errno) }
        defer { close(input) }

        var info = stat()
        guard fstat(input, &info) == 0 else {
            throw FileMoveError.system(operation: "read", path: source.path, code: errno)
        }
        let total = Int64(info.st_size)

        // A leftover partial can only be ours, from an interrupted earlier attempt.
        unlink(partial.path)
        let output = open(partial.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard output >= 0 else { throw FileMoveError.system(operation: "write", path: partial.path, code: errno) }
        var outputIsOpen = true
        defer { if outputIsOpen { close(output) } }

        let bufferSize = 4 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16_384)
        defer { buffer.deallocate() }

        var copied: Int64 = 0
        var lastReport = Date.distantPast
        progress(0, total)
        while true {
            if isCancelled() { throw FileMoveError.cancelled }
            let readCount = read(input, buffer, bufferSize)
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                throw FileMoveError.system(operation: "read", path: source.path, code: errno)
            }
            var written = 0
            while written < readCount {
                let count = write(output, buffer + written, readCount - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw FileMoveError.system(operation: "write", path: partial.path, code: errno)
                }
                written += count
            }
            copied += Int64(readCount)
            if Date().timeIntervalSince(lastReport) > 0.1 {
                lastReport = Date()
                progress(copied, total)
            }
        }

        guard fsync(output) == 0 else {
            throw FileMoveError.system(operation: "write", path: partial.path, code: errno)
        }
        outputIsOpen = false
        guard close(output) == 0 else {
            throw FileMoveError.system(operation: "write", path: partial.path, code: errno)
        }

        var written = stat()
        guard stat(partial.path, &written) == 0, Int64(written.st_size) == total, copied == total else {
            throw FileMoveError.verificationFailed(source)
        }
        progress(total, total)

        // Best effort: extended attributes (Finder tags…), permissions and dates.
        // A destination volume that cannot hold them must not fail the move.
        copyfile(source.path, partial.path, nil, copyfile_flags_t(COPYFILE_METADATA))
        copyDates(from: source, to: partial)
    }
}
