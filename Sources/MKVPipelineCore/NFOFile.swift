import Foundation

/// The NFO that tinyMediaManager writes beside a video: the same name with an `.nfo` extension.
public enum NFOFile {
    /// The NFO beside `video` under the name it really has, or `nil` if there is none. As in the
    /// scan, the name is matched whatever its case, so `Film.NFO` belongs to `Film.mkv`.
    public static func url(for video: URL) -> URL? {
        let folder = video.deletingLastPathComponent()
        let expected = video.deletingPathExtension().appendingPathExtension("nfo").lastPathComponent
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        let name = names.first { $0 == expected } ?? names.first { $0.lowercased() == expected.lowercased() }
        return name.map { folder.appendingPathComponent($0) }
    }
}
