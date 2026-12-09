import Foundation
import Testing
@testable import MKVPipelineCore

@Suite struct TrailerSelectionTests {
    /// A library with one busy movie folder and plenty around it that must never be touched.
    private final class Library {
        let tree: TemporaryDirectory
        let trash: URL
        var heat: URL { tree.url.appendingPathComponent("Library/Heat (1995)") }

        init() throws {
            tree = try TemporaryDirectory()
            trash = tree.url.appendingPathComponent("Trash")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            for path in [
                "Heat (1995)/Heat (1995).mkv", "Heat (1995)/Heat (1995).nfo",
                "Heat (1995)/Heat (1995) Extended.mkv", "Heat (1995)/Heat (1995) Extended.nfo",
                "Heat (1995)/clip.mkv", "Heat (1995)/teaser.mkv", "Heat (1995)/Heat (1995)-trailer.mkv",
                "Heat (1995)/poster.jpg", "Heat (1995)/notes.txt",
                "Heat (1995)/trailers/a.mkv", "Heat (1995)/trailers/notes.txt",
                "Heat (1995)/Old-trailer.mkv", "Heat (1995)/Old-trailer.nfo",
                "Heat (1995)/extras/Making of.mkv",
                "Heat (1995)/Sequel/Sequel.mkv", "Heat (1995)/Sequel/Sequel.nfo", "Heat (1995)/Sequel/x.mkv",
                "Alien (1979)/Alien (1979).mkv", "Alien (1979)/Alien (1979).nfo", "Alien (1979)/loose.mkv",
                "Alien (1979)/trailers/t.mkv", "stray.mkv",
            ] {
                try tree.file("Library/" + path, contents: path)
            }
        }

        func file(_ path: String) -> URL { tree.url.appendingPathComponent("Library/" + path) }

        /// Every file and folder in the library, relative to it.
        func listing() -> Set<String> {
            let root = tree.url.appendingPathComponent("Library").standardizedFileURL.path
            let items = FileManager.default.enumerator(atPath: root)?.allObjects as? [String] ?? []
            return Set(items)
        }

        func contents(_ path: String) -> String? {
            try? String(contentsOf: file(path), encoding: .utf8)
        }

        /// Stands in for the Trash, which tests must not fill: files are moved into a folder of the test's own.
        var disposal: FileDisposal {
            let trash = trash
            return FileDisposal(
                trash: { file in
                    try FileManager.default.moveItem(at: file, to: trash.appendingPathComponent(UUID().uuidString + " " + file.lastPathComponent))
                },
                delete: { try FileManager.default.removeItem(at: $0) }
            )
        }

        var trashed: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).map { String($0.dropFirst(37)) }.sorted()
        }
    }

    private func names(_ urls: [URL], in folder: URL) -> [String] {
        urls.map { String($0.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)) }.sorted()
    }

    @Test func plansOnlyTheMoviesOwnTrailersAndCandidatesThatHaveNoNFO() throws {
        let library = try Library()
        let plan = try TrailerSelection.plan(choosing: library.file("Heat (1995)/clip.mkv"), inMovieFolder: library.heat)

        #expect(names([plan.destination], in: library.heat) == ["trailer.mkv"])
        #expect(names(plan.currentTrailers, in: library.heat) == ["Heat (1995)-trailer.mkv"])
        #expect(names(plan.otherCandidates, in: library.heat) == ["teaser.mkv", "trailers/a.mkv"])
        #expect(names(plan.kept, in: library.heat) == ["Old-trailer.mkv"])

        // A version, a video of another movie, and a video in a folder that is no movie cannot be chosen.
        #expect(throws: TrailerSelectionError.notACandidate) {
            try TrailerSelection.plan(choosing: library.file("Heat (1995)/Heat (1995) Extended.mkv"), inMovieFolder: library.heat)
        }
        #expect(throws: TrailerSelectionError.notACandidate) {
            try TrailerSelection.plan(choosing: library.file("Alien (1979)/loose.mkv"), inMovieFolder: library.heat)
        }
        #expect(throws: TrailerSelectionError.notACandidate) {
            try TrailerSelection.plan(choosing: library.file("Heat (1995)/Sequel/x.mkv"), inMovieFolder: library.heat)
        }
        #expect(throws: TrailerSelectionError.notAMovie) {
            try TrailerSelection.plan(choosing: library.file("stray.mkv"), inMovieFolder: library.file(""))
        }
    }

    @Test func choosingACandidateChangesNothingButThatMoviesTrailersAndCandidates() throws {
        let library = try Library()
        let before = library.listing()
        let plan = try TrailerSelection.plan(choosing: library.file("Heat (1995)/clip.mkv"), inMovieFolder: library.heat)
        let result = try TrailerSelection.perform(plan, disposal: library.disposal)

        let gone: Set = ["Heat (1995)/clip.mkv", "Heat (1995)/teaser.mkv", "Heat (1995)/Heat (1995)-trailer.mkv", "Heat (1995)/trailers/a.mkv"]
        #expect(library.listing() == before.subtracting(gone).union(["Heat (1995)/trailer.mkv"]))
        #expect(library.contents("Heat (1995)/trailer.mkv") == "Heat (1995)/clip.mkv")
        #expect(library.trashed == ["Heat (1995)-trailer.mkv", "a.mkv", "teaser.mkv"])
        #expect(result.trashed.count == 3 && result.deleted.isEmpty && result.failures.isEmpty)
        // The trailers folder still holds a text file, so it stays.
        #expect(result.removedFolders.isEmpty)
        #expect(library.contents("Heat (1995)/Old-trailer.mkv") != nil, "a trailer with an NFO is kept")
        #expect(library.contents("Heat (1995)/Heat (1995).mkv") == "Heat (1995)/Heat (1995).mkv")
    }

    @Test func replacesTheCurrentTrailerAndRemovesAnEmptiedTrailersFolder() throws {
        let library = try Library()
        try FileManager.default.removeItem(at: library.file("Heat (1995)/trailers/notes.txt"))
        // Only dotfiles will be left in the trailers folder, which makes it count as empty.
        for dotfile in [".DS_Store", "._a.mkv", ".hidden"] {
            try library.tree.file("Library/Heat (1995)/trailers/" + dotfile)
        }
        try library.tree.file("Library/Heat (1995)/trailer.mkv", contents: "the old trailer")
        let before = library.listing()

        let plan = try TrailerSelection.plan(choosing: library.file("Heat (1995)/trailers/a.mkv"), inMovieFolder: library.heat)
        #expect(names(plan.currentTrailers, in: library.heat) == ["Heat (1995)-trailer.mkv", "trailer.mkv"])
        let result = try TrailerSelection.perform(plan, disposal: library.disposal)

        let gone: Set = [
            "Heat (1995)/clip.mkv", "Heat (1995)/teaser.mkv", "Heat (1995)/Heat (1995)-trailer.mkv",
            "Heat (1995)/trailers", "Heat (1995)/trailers/a.mkv", "Heat (1995)/trailers/.DS_Store",
            "Heat (1995)/trailers/._a.mkv", "Heat (1995)/trailers/.hidden",
        ]
        #expect(library.listing() == before.subtracting(gone))
        #expect(library.contents("Heat (1995)/trailer.mkv") == "Heat (1995)/trailers/a.mkv")
        #expect(library.trashed == ["Heat (1995)-trailer.mkv", "clip.mkv", "teaser.mkv", "trailer.mkv"])
        #expect(names(result.removedFolders, in: library.heat) == ["trailers"])
        // Another movie's trailers folder is not this movie's business.
        #expect(library.contents("Alien (1979)/trailers/t.mkv") != nil)
    }

    @Test func aTrailersFolderHoldingMoreThanDotfilesIsLeftWithEverythingInIt() throws {
        for blocker in ["notes.txt", ".thumbnails/cache.bin"] {
            let library = try Library()
            try FileManager.default.removeItem(at: library.file("Heat (1995)/trailers/notes.txt"))
            try library.tree.file("Library/Heat (1995)/trailers/.DS_Store")
            // A visible file, or a hidden folder, means the folder is not empty.
            try library.tree.file("Library/Heat (1995)/trailers/" + blocker)
            let before = library.listing()

            let plan = try TrailerSelection.plan(choosing: library.file("Heat (1995)/trailers/a.mkv"), inMovieFolder: library.heat)
            let result = try TrailerSelection.perform(plan, disposal: library.disposal)

            #expect(result.removedFolders.isEmpty)
            let gone: Set = ["Heat (1995)/clip.mkv", "Heat (1995)/teaser.mkv", "Heat (1995)/Heat (1995)-trailer.mkv", "Heat (1995)/trailers/a.mkv"]
            #expect(library.listing() == before.subtracting(gone).union(["Heat (1995)/trailer.mkv"]), "nothing else went, the dotfile included")
        }
    }

    @Test func aTrailerWithAnNFOIsNeverReplaced() throws {
        let library = try Library()
        try library.tree.file("Library/Heat (1995)/trailer.mkv", contents: "the old trailer")
        try library.tree.file("Library/Heat (1995)/trailer.nfo")
        let before = library.listing()
        #expect(throws: TrailerSelectionError.destinationKept) {
            try TrailerSelection.plan(choosing: library.file("Heat (1995)/clip.mkv"), inMovieFolder: library.heat)
        }
        #expect(library.listing() == before)
    }

    @Test func aPlanThatHasGoneStaleRemovesLessNeverMore() throws {
        let library = try Library()
        try library.tree.file("Library/Heat (1995)/trailer.mkv", contents: "the old trailer")
        let plan = try TrailerSelection.plan(choosing: library.file("Heat (1995)/clip.mkv"), inMovieFolder: library.heat)

        // Since the plan was made: the old trailer has gone, and a candidate has been given an NFO.
        try FileManager.default.removeItem(at: library.file("Heat (1995)/trailer.mkv"))
        try library.tree.file("Library/Heat (1995)/teaser.nfo")
        let result = try TrailerSelection.perform(plan, disposal: library.disposal)

        #expect(library.contents("Heat (1995)/trailer.mkv") == "Heat (1995)/clip.mkv", "the new trailer is not mistaken for the old one")
        #expect(library.contents("Heat (1995)/teaser.mkv") != nil)
        #expect(result.failures.map(\.file.lastPathComponent) == ["teaser.mkv"])
        #expect(result.failures.first?.reason == "It has an NFO beside it.")
        #expect(library.trashed == ["Heat (1995)-trailer.mkv", "a.mkv"])
    }

    @Test func refusesToRemoveAnythingThatIsNotALooseMKVOfTheMovie() throws {
        let library = try Library()
        try FileManager.default.createSymbolicLink(
            at: library.file("Heat (1995)/link.mkv"), withDestinationURL: library.file("stray.mkv")
        )
        let before = library.listing()
        // No such plan comes out of `plan`; this is what `perform` does if handed one anyway.
        let forbidden = [
            "Heat (1995)/Heat (1995).mkv", "Heat (1995)/Heat (1995).nfo", "Heat (1995)/poster.jpg", "Heat (1995)/notes.txt",
            "Heat (1995)/extras/Making of.mkv", "Heat (1995)/Sequel/x.mkv", "Heat (1995)/Sequel/Sequel.mkv",
            "Heat (1995)/Old-trailer.mkv", "Heat (1995)/trailers/../../stray.mkv", "Heat (1995)/link.mkv",
            "Heat (1995)/trailers", "Alien (1979)/loose.mkv", "Alien (1979)/trailers/t.mkv", "stray.mkv",
        ].map(library.file)
        let plan = TrailerSelectionPlan(
            movieFolder: library.heat, candidate: library.file("Heat (1995)/clip.mkv"),
            destination: library.heat.appendingPathComponent("trailer.mkv"),
            currentTrailers: [], otherCandidates: forbidden, kept: []
        )
        let result = try TrailerSelection.perform(plan, disposal: library.disposal)

        #expect(result.failures.count == forbidden.count)
        #expect(library.trashed.isEmpty && result.deleted.isEmpty)
        #expect(library.listing() == before.subtracting(["Heat (1995)/clip.mkv"]).union(["Heat (1995)/trailer.mkv"]))
    }

    @Test func deletesOutrightOnlyWhereTheVolumeHasNoTrash() throws {
        let library = try Library()
        let plan = try TrailerSelection.plan(choosing: library.file("Heat (1995)/clip.mkv"), inMovieFolder: library.heat)

        // Any other failure to trash leaves the file where it is.
        let denied = FileDisposal(
            trash: { _ in throw CocoaError(.fileWriteNoPermission) },
            delete: { try FileManager.default.removeItem(at: $0) }
        )
        #expect(throws: CocoaError.self) { try denied.remove(library.file("Heat (1995)/teaser.mkv")) }
        #expect(library.contents("Heat (1995)/teaser.mkv") != nil)

        let noTrash = FileDisposal(
            trash: { _ in throw CocoaError(.featureUnsupported) },
            delete: { try FileManager.default.removeItem(at: $0) }
        )
        let result = try TrailerSelection.perform(plan, disposal: noTrash)
        #expect(result.trashed.isEmpty && result.failures.isEmpty)
        #expect(names(result.deleted, in: library.heat) == ["Heat (1995)-trailer.mkv", "teaser.mkv", "trailers/a.mkv"])
        #expect(library.contents("Heat (1995)/teaser.mkv") == nil)
        #expect(library.contents("Heat (1995)/trailer.mkv") == "Heat (1995)/clip.mkv")
    }
}
