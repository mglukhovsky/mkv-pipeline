import Foundation

/// A place movies are archived to: a folder that holds one folder per movie, under a name of the
/// user's choosing.
public struct ArchiveLibrary: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var path: String

    public init(id: UUID = UUID(), name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Why a movie's folder cannot be archived here right now, or `nil` if it can.
    public func obstacle(toArchiving movieFolder: URL) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "The library's folder was not found."
        }
        if movieFolder.deletingLastPathComponent().standardizedFileURL.path == url.standardizedFileURL.path {
            return "“\(movieFolder.lastPathComponent)” is already in this library."
        }
        if FileMover.existingItem(named: movieFolder.lastPathComponent, in: url) != nil {
            return "“\(movieFolder.lastPathComponent)” already exists in this library."
        }
        return nil
    }
}
