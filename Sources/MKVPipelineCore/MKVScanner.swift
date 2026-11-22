import Foundation

public struct ScannedFile: Hashable, Sendable {
    public let url: URL
    public let relativePath: String
    public let fileSize: Int64
    public let created: Date?
    public let modified: Date?
    /// True when `<same name>.nfo` sits beside the file.
    public let hasNFO: Bool
}

public struct ScannedLibrary: Sendable {
    public var files: [ScannedFile]
    /// Folders holding a `tvshow.nfo`, relative to the scanned folder ("" for the folder itself).
    public var tvShowFolders: Set<String>
}

public enum MKVScanner {
    /// Finds `.mkv` files under `root`, skipping hidden files and any directory in `excluding`.
    public static func scan(root: URL, recursive: Bool, excluding: [URL] = []) throws -> [ScannedFile] {
        try scanLibrary(root: root, recursive: recursive, excluding: excluding).files
    }

    /// As `scan`, and also notes the NFO files that mark tinyMediaManager's movies, episodes and shows.
    public static func scanLibrary(root: URL, recursive: Bool, excluding: [URL] = []) throws -> ScannedLibrary {
        let root = root.standardizedFileURL
        // Surfaces a real error (missing folder, no permission) instead of an empty listing.
        _ = try FileManager.default.contentsOfDirectory(atPath: root.path)

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }

        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: options, errorHandler: { _, _ in true }
        ) else { return ScannedLibrary(files: [], tvShowFolders: []) }

        let rootComponents = root.pathComponents
        let excluded = Set(excluding.map { $0.standardizedFileURL.path })
        var videos: [(url: URL, values: URLResourceValues)] = []
        var nfoStems: Set<String> = []
        var tvShowFolders: Set<String> = []

        func relativePath(_ url: URL) -> String {
            url.pathComponents.dropFirst(rootComponents.count).joined(separator: "/")
        }

        for case let item as URL in enumerator {
            let url = item.standardizedFileURL
            if excluded.contains(url.path) {
                enumerator.skipDescendants()
                continue
            }
            switch url.pathExtension.lowercased() {
            case "mkv":
                guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                videos.append((url, values))
            case "nfo":
                if url.lastPathComponent.lowercased() == "tvshow.nfo" {
                    tvShowFolders.insert(relativePath(url.deletingLastPathComponent()))
                } else {
                    nfoStems.insert(url.deletingPathExtension().path.lowercased())
                }
            default:
                continue
            }
        }

        let files = videos.map { url, values in
            ScannedFile(
                url: url,
                relativePath: relativePath(url),
                fileSize: Int64(values.fileSize ?? 0),
                created: values.creationDate,
                modified: values.contentModificationDate,
                hasNFO: nfoStems.contains(url.deletingPathExtension().path.lowercased())
            )
        }
        return ScannedLibrary(files: files, tvShowFolders: tvShowFolders)
    }
}
