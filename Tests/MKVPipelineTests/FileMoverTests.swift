import Foundation
import Testing
@testable import MKVPipelineCore

@Suite struct FileMoverTests {
    /// A movie folder as tinyMediaManager leaves it, with a subfolder, a hidden file and a link.
    private func makeMovie(in scratch: TemporaryDirectory) throws -> URL {
        try scratch.file("incoming/Heat (1995)/Heat (1995).mkv", contents: String(repeating: "matroska", count: 50_000))
        try scratch.file("incoming/Heat (1995)/Heat (1995).nfo", contents: "<movie/>")
        try scratch.file("incoming/Heat (1995)/trailer.mkv", contents: "trailer")
        try scratch.file("incoming/Heat (1995)/extras/Making of.mkv", contents: "extra")
        try scratch.file("incoming/Heat (1995)/.DS_Store", contents: "finder")
        let movie = scratch.url.appendingPathComponent("incoming/Heat (1995)")
        try FileManager.default.createSymbolicLink(
            atPath: movie.appendingPathComponent("poster.jpg").path, withDestinationPath: "extras/Making of.mkv"
        )
        return movie
    }

    private func listing(_ folder: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test(arguments: [FileMover.Strategy.automatic, .copy])
    func movesAFolderWithEverythingInIt(strategy: FileMover.Strategy) throws {
        let scratch = try TemporaryDirectory()
        let movie = try makeMovie(in: scratch)
        let library = scratch.url.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let modified = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: movie.appendingPathComponent("Heat (1995).mkv").path)
        let before = listing(movie)

        let reported = ProgressLog()
        let destination = try FileMover.moveFolder(movie, intoDirectory: library, strategy: strategy) { copied, total in
            reported.append(copied, total)
        }

        #expect(destination.path == library.appendingPathComponent("Heat (1995)").path)
        #expect(!FileManager.default.fileExists(atPath: movie.path))
        #expect(listing(destination) == before)
        #expect(try String(contentsOf: destination.appendingPathComponent("Heat (1995).mkv"), encoding: .utf8).count == 400_000)
        #expect(try String(contentsOf: destination.appendingPathComponent("extras/Making of.mkv"), encoding: .utf8) == "extra")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("poster.jpg").path) == "extras/Making of.mkv")
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.path) == ["Heat (1995)"], "no partial copy is left behind")
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.appendingPathComponent("Heat (1995).mkv").path)
        #expect(attributes[.modificationDate] as? Date == modified)
        if strategy == .copy {
            // The four files' bytes; the link and the folders have none to copy.
            let everything: Int64 = 400_000 + 8 + 7 + 5 + 6
            #expect(reported.last?.0 == everything)
            #expect(reported.last?.1 == everything)
        }
    }

    @Test(arguments: [FileMover.Strategy.automatic, .copy])
    func neverMergesIntoOrReplacesAFolderOfTheSameName(strategy: FileMover.Strategy) throws {
        let scratch = try TemporaryDirectory()
        let movie = try makeMovie(in: scratch)
        // The same name in another case counts as the same movie.
        let existing = try scratch.file("Movies/heat (1995)/other.mkv", contents: "already archived").deletingLastPathComponent()
        let before = listing(movie)

        #expect(throws: FileMoveError.destinationExists(existing)) {
            try FileMover.moveFolder(movie, intoDirectory: existing.deletingLastPathComponent(), strategy: strategy)
        }
        #expect(listing(existing) == ["other.mkv"])
        #expect(listing(movie) == before)
    }

    @Test func cancellingACopyLeavesTheSourceAndNoPartialFolder() throws {
        let scratch = try TemporaryDirectory()
        let movie = try makeMovie(in: scratch)
        let library = scratch.url.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let before = listing(movie)

        // Cancelled part-way: after the first few items have been copied.
        let checks = Counter()
        #expect(throws: FileMoveError.cancelled) {
            try FileMover.moveFolder(movie, intoDirectory: library, strategy: .copy, isCancelled: { checks.next() > 4 })
        }
        #expect(listing(movie) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.path).isEmpty)
    }

    @Test func refusesALibraryThatIsMissingOrInsideTheMovie() throws {
        let scratch = try TemporaryDirectory()
        let movie = try makeMovie(in: scratch)
        let before = listing(movie)
        // As when the library's drive is not connected: its folder is not created somewhere else.
        let missing = scratch.url.appendingPathComponent("Volumes/NAS/Movies")
        #expect(throws: FileMoveError.destinationMissing(missing)) {
            try FileMover.moveFolder(movie, intoDirectory: missing)
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("Volumes").path))

        #expect(throws: FileMoveError.destinationInsideSource(movie)) {
            try FileMover.moveFolder(movie, intoDirectory: movie.appendingPathComponent("extras"))
        }
        let file = movie.appendingPathComponent("trailer.mkv")
        #expect(throws: FileMoveError.notAFolder(file)) {
            try FileMover.moveFolder(file, intoDirectory: scratch.url)
        }
        #expect(listing(movie) == before)
    }
}

private final class ProgressLog: @unchecked Sendable {
    private var entries: [(Int64, Int64)] = []
    func append(_ copied: Int64, _ total: Int64) { entries.append((copied, total)) }
    var last: (Int64, Int64)? { entries.last }
}

private final class Counter: @unchecked Sendable {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}
