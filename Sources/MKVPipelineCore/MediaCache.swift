import Foundation

/// Media details remembered between launches, so a file is read with MediaInfo once and then again
/// only when its size or modification date has changed.
public struct MediaCache: Sendable {
    /// Raised whenever what is stored, or how it is read from a file, changes meaning.
    static let version = 1
    /// An entry no listing has asked for in this long is dropped.
    static let lifetime: TimeInterval = 180 * 24 * 3600

    struct Entry: Codable, Sendable {
        var fileSize: Int64
        var modified: Date?
        var details: MediaDetails
        var lastUsed: Date
    }

    private struct Document: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    private var entries: [String: Entry] = [:]
    /// True when there is something to save that the file on disk does not have.
    public private(set) var hasUnsavedChanges = false

    public init() {}

    public var count: Int { entries.count }

    /// `~/Library/Application Support/MKV Pipeline/media-cache.json`: outside any project or
    /// temporary folder, in a folder only its owner can open.
    public static var defaultFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MKV Pipeline", isDirectory: true)
            .appendingPathComponent("media-cache.json")
    }

    /// The details stored for the file at `path`, if it still has the size and date it was read with.
    public mutating func details(forPath path: String, fileSize: Int64, modified: Date?, now: Date = Date()) -> MediaDetails? {
        guard let entry = entries[path], entry.fileSize == fileSize, Self.isSameDate(entry.modified, modified) else {
            return nil
        }
        // Noted at most once a day, so that listing a folder does not rewrite the cache every time.
        if now.timeIntervalSince(entry.lastUsed) > 24 * 3600 {
            entries[path]?.lastUsed = now
            hasUnsavedChanges = true
        }
        return entry.details
    }

    public mutating func store(_ details: MediaDetails, forPath path: String, fileSize: Int64, modified: Date?, now: Date = Date()) {
        if let entry = entries[path], entry.details == details, entry.fileSize == fileSize, Self.isSameDate(entry.modified, modified) {
            return
        }
        entries[path] = Entry(fileSize: fileSize, modified: modified, details: details, lastUsed: now)
        hasUnsavedChanges = true
    }

    public mutating func remove(path: String) {
        if entries.removeValue(forKey: path) != nil { hasUnsavedChanges = true }
    }

    /// Notes that the present contents have been handed over to be saved.
    public mutating func markSaved() {
        hasUnsavedChanges = false
    }

    /// The same moment, allowing for the different rounding of the two ways a file's date is read.
    private static func isSameDate(_ first: Date?, _ second: Date?) -> Bool {
        switch (first, second) {
        case (nil, nil): true
        case (let first?, let second?): abs(first.timeIntervalSince(second)) < 0.001
        default: false
        }
    }

    /// Reads a saved cache. A missing, unreadable or outdated file gives an empty one: everything
    /// is then simply read again.
    public static func load(from file: URL, now: Date = Date()) -> MediaCache {
        var cache = MediaCache()
        guard let data = try? Data(contentsOf: file),
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.version == version
        else { return cache }
        cache.entries = document.entries.filter { now.timeIntervalSince($0.value.lastUsed) < lifetime }
        cache.hasUnsavedChanges = cache.entries.count != document.entries.count
        return cache
    }

    /// Writes the cache, replacing the file in one step. The folder and the file are readable by
    /// their owner only.
    public func save(to file: URL) throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let data = try JSONEncoder().encode(Document(version: Self.version, entries: entries))

        // Created owner-only from the start, then moved into place.
        let partial = folder.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: partial.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(partial.path, file.path) == 0 else {
            unlink(partial.path)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
