import Foundation
import Testing
@testable import MKVPipeline
@testable import MKVPipelineCore

@Suite struct MediaCacheTests {
    private let details = MediaDetails(
        container: "Matroska", segmentTitle: "Amélie", duration: 7320, overallBitRate: 30_000_000,
        video: VideoTrack(codec: "HEVC", profile: "Main 10", bitRate: 28_000_000, width: 3840, height: 2160, source: "Blu-ray"),
        audioTracks: [AudioTrack(id: 0, trackNumber: 2, title: "Surround", codec: "DTS", language: "fr", channels: 6, channelLayout: "L R C LFE Ls Rs")],
        subtitleTrackCount: 3
    )
    private let modified = Date(timeIntervalSinceReferenceDate: 800_000_000.123456)

    @Test func returnsDetailsOnlyWhileTheFilesSizeAndDateAreUnchanged() {
        var cache = MediaCache()
        cache.store(details, forPath: "/library/film.mkv", fileSize: 1000, modified: modified)

        #expect(cache.details(forPath: "/library/film.mkv", fileSize: 1000, modified: modified) == details)
        // The same date as another API rounds it.
        #expect(cache.details(forPath: "/library/film.mkv", fileSize: 1000, modified: modified.addingTimeInterval(0.0000004)) == details)
        #expect(cache.details(forPath: "/library/film.mkv", fileSize: 1001, modified: modified) == nil)
        #expect(cache.details(forPath: "/library/film.mkv", fileSize: 1000, modified: modified.addingTimeInterval(1)) == nil)
        #expect(cache.details(forPath: "/library/film.mkv", fileSize: 1000, modified: nil) == nil)
        #expect(cache.details(forPath: "/library/other.mkv", fileSize: 1000, modified: modified) == nil)

        cache.remove(path: "/library/film.mkv")
        #expect(cache.details(forPath: "/library/film.mkv", fileSize: 1000, modified: modified) == nil)
    }

    @Test func savesToAFileOnlyItsOwnerCanReadAndLoadsItBack() throws {
        let scratch = try TemporaryDirectory()
        let file = scratch.url.appendingPathComponent("MKV Pipeline/media-cache.json")
        var cache = MediaCache()
        cache.store(details, forPath: "/library/Ünï film.mkv", fileSize: 1000, modified: modified)
        #expect(cache.hasUnsavedChanges)
        try cache.save(to: file)
        try cache.save(to: file)

        func permissions(_ url: URL) throws -> Int {
            (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        }
        #expect(try permissions(file) == 0o600)
        #expect(try permissions(file.deletingLastPathComponent()) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["media-cache.json"])

        var loaded = MediaCache.load(from: file)
        #expect(loaded.count == 1 && !loaded.hasUnsavedChanges)
        #expect(loaded.details(forPath: "/library/Ünï film.mkv", fileSize: 1000, modified: modified) == details)
    }

    @Test func aMissingDamagedOrOutdatedFileGivesAnEmptyCacheAndUnusedEntriesAreDropped() throws {
        let scratch = try TemporaryDirectory()
        #expect(MediaCache.load(from: scratch.url.appendingPathComponent("none.json")).count == 0)
        #expect(MediaCache.load(from: try scratch.file("damaged.json", contents: "{ not json")).count == 0)
        #expect(MediaCache.load(from: try scratch.file("old.json", contents: #"{"version":0,"entries":{}}"#)).count == 0)

        let file = scratch.url.appendingPathComponent("cache.json")
        let longAgo = Date().addingTimeInterval(-200 * 24 * 3600)
        var cache = MediaCache()
        cache.store(details, forPath: "/gone.mkv", fileSize: 1, modified: nil, now: longAgo)
        cache.store(details, forPath: "/kept.mkv", fileSize: 1, modified: nil, now: longAgo)
        // Asked for since: it stays.
        #expect(cache.details(forPath: "/kept.mkv", fileSize: 1, modified: nil) != nil)
        try cache.save(to: file)

        var loaded = MediaCache.load(from: file)
        #expect(loaded.count == 1)
        #expect(loaded.details(forPath: "/kept.mkv", fileSize: 1, modified: nil) != nil)
    }

    /// The cache is what the app trusts instead of the file, so this replaces the file's contents
    /// behind its back: only a real read would notice.
    @MainActor @Test func unchangedFilesAreNotReadAgainUntilRefreshOrAChange() async throws {
        let scratch = try TemporaryDirectory()
        let fixture = try #require(Bundle.module.url(forResource: "tiny", withExtension: "mkv", subdirectory: "Fixtures"))
        let folder = scratch.url.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["one.mkv", "two.mkv"] {
            try FileManager.default.copyItem(at: fixture, to: folder.appendingPathComponent(name))
        }
        let cacheFile = scratch.url.appendingPathComponent("support/media-cache.json")
        let defaults = InMemoryDefaults()

        // First launch: both files are read, and what was read is saved.
        let first = AppModel(defaults: defaults, mediaCacheFile: cacheFile)
        defer { first.preview.player?.shutdown() }
        first.mkvFolder = folder
        try await waitUntil { !first.isScanning && first.files.count == 2 && first.pendingMediaCount == 0 }
        await first.finishSavingMediaCache()
        #expect(MediaCache.load(from: cacheFile).count == 2)

        // Behind the app's back, one.mkv becomes unreadable while keeping its size and date.
        let one = folder.appendingPathComponent("one.mkv")
        let attributes = try FileManager.default.attributesOfItem(atPath: one.path)
        let size = try #require(attributes[.size] as? Int)
        try Data(repeating: 0x20, count: size).write(to: one)
        try FileManager.default.setAttributes([.modificationDate: try #require(attributes[.modificationDate])], ofItemAtPath: one.path)

        // Second launch: nothing is read; the details come from the cache at once.
        let second = AppModel(defaults: defaults, mediaCacheFile: cacheFile)
        defer { second.preview.player?.shutdown() }
        try await waitUntil { !second.isScanning && second.files.count == 2 }
        #expect(second.pendingMediaCount == 0)
        #expect(second.files.map(\.segmentTitle) == ["Tiny Fixture", "Tiny Fixture"])
        #expect(second.logEntries.contains { $0.message.hasPrefix("Media details of 2 files taken from the cache") })

        // A file whose date has changed is read again; the other still is not.
        let two = folder.appendingPathComponent("two.mkv")
        try MKVPropEdit.setSegmentTitle("Changed", of: two, tool: try #require(MKVPropEdit.locateTool()))
        second.rescan()
        try await waitUntil { !second.isScanning && second.pendingMediaCount == 0 && second.files.last?.segmentTitle == "Changed" }
        #expect(second.files.first?.segmentTitle == "Tiny Fixture")

        // A title edited in the app is remembered as edited.
        second.setSegmentTitle("Edited here", for: try #require(second.files.last))
        try await waitUntil { second.titleWrites.isEmpty }
        await second.finishSavingMediaCache()
        var afterEdit = MediaCache.load(from: cacheFile)
        let edited = try #require(second.files.last)
        #expect(afterEdit.details(forPath: edited.id, fileSize: edited.fileSize, modified: edited.modified)?.segmentTitle == "Edited here")

        // Refresh reads everything, cache or no cache, and so finds one.mkv out.
        second.refreshMetadata()
        try await waitUntil { !second.isScanning && second.pendingMediaCount == 0 }
        #expect(second.files.first?.details == nil)
        #expect(second.files.last?.segmentTitle == "Edited here")
        await second.finishSavingMediaCache()

        // What was learned is what the next launch starts from.
        var saved = MediaCache.load(from: cacheFile)
        #expect(saved.count == 1)
        let changed = try #require(second.files.last)
        #expect(saved.details(forPath: changed.id, fileSize: changed.fileSize, modified: changed.modified)?.segmentTitle == "Edited here")
    }
}
