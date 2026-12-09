import AppKit
import Testing
@testable import MKVPipeline
@testable import MKVPipelineCore

@MainActor @Suite struct AppModelTests {
    /// A model on in-memory preferences, with three copies of the fixture to list.
    private final class Scene {
        let tree: TemporaryDirectory
        let model: AppModel
        private let defaults = InMemoryDefaults()

        @MainActor init() throws {
            tree = try TemporaryDirectory()
            let fixture = try #require(Bundle.module.url(forResource: "tiny", withExtension: "mkv", subdirectory: "Fixtures"))
            for name in ["Alpha S01E01.mkv", "Beta (2019).mkv", "Sub/Gamma S01E02.mkv"] {
                let file = tree.url.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: fixture, to: file)
            }
            model = AppModel(defaults: defaults)
        }

        /// A movie as tinyMediaManager lays it out: a folder with a video, its NFO and whatever else is
        /// named. Unless told otherwise it has its trailer, as a movie must to be archived.
        @discardableResult
        func makeMovie(_ name: String, with others: [String] = ["trailer.mkv"]) throws -> URL {
            let fixture = try #require(Bundle.module.url(forResource: "tiny", withExtension: "mkv", subdirectory: "Fixtures"))
            let folder = tree.url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try tree.file("\(name)/\(name).nfo")
            for file in ["\(name).mkv"] + others {
                if file.hasSuffix(".mkv") {
                    try FileManager.default.copyItem(at: fixture, to: folder.appendingPathComponent(file))
                } else {
                    try tree.file("\(name)/\(file)")
                }
            }
            return folder
        }

        /// An existing folder to archive into. It lies inside the MKV folder, where it must not be listed.
        func makeLibraryFolder(_ name: String = "Movies") throws -> URL {
            let folder = tree.url.appendingPathComponent("Archive/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        @MainActor func makeSecondModel() -> AppModel {
            AppModel(defaults: defaults)
        }

        @MainActor func settle(fileCount: Int) async throws {
            try await waitUntil { [model] in
                !model.isScanning && model.files.count == fileCount && model.pendingMediaCount == 0
            }
        }

        @MainActor func tearDown() {
            model.preview.player?.shutdown()
        }
    }

    @Test func listsFolderReadsMediaInfoAndFiltersByRegularExpression() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model

        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 2)
        #expect(model.visibleFiles.map(\.relativePath) == ["Alpha S01E01.mkv", "Beta (2019).mkv"])

        model.isRecursive = true
        try await scene.settle(fileCount: 3)
        #expect(model.visibleFiles.map(\.relativePath) == ["Alpha S01E01.mkv", "Beta (2019).mkv", "Sub/Gamma S01E02.mkv"])
        #expect(model.visibleFiles.allSatisfy { $0.segmentTitle == "Tiny Fixture" })
        #expect(model.visibleFiles.allSatisfy { $0.audioSummary == "en, de" && $0.resolutionText == "64×36" })

        model.selection = [model.visibleFiles[1].id]
        model.searchText = #"s\d\de\d\d"#
        #expect(model.visibleFiles.map(\.filename) == ["Alpha S01E01.mkv", "Gamma S01E02.mkv"])
        #expect(model.selection.isEmpty, "a filtered-out file does not stay selected")

        model.searchText = #"s\d\de\d\d("#
        #expect(model.searchError != nil)
        #expect(model.visibleFiles.count == 2, "an unfinished pattern keeps the last valid filter")
        #expect(!model.canSaveCurrentSearch)

        model.searchText = ""
        #expect(model.visibleFiles.count == 3)
    }

    @Test func archivingAMovieMovesItsWholeFolderToTheLibraryAndSelectsTheNextRow() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        let source = try scene.makeMovie("Heat (1995)", with: ["trailer.mkv", "poster.jpg"])
        let folder = try scene.makeLibraryFolder()

        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        model.addArchiveLibrary(name: "  Films ", folder: folder)
        try await scene.settle(fileCount: 5)
        let library = try #require(model.archiveLibraries.first)
        #expect(library.name == "Films")
        #expect(model.visibleRows.map(\.name) == ["Alpha S01E01.mkv", "Beta (2019).mkv", "Gamma S01E02.mkv", "Heat (1995)"])
        let movie = model.visibleRows[3]

        // Only movies can be archived: a loose file is in none.
        model.selection = [model.visibleRows[0].id]
        #expect(model.selectedMovies.isEmpty)
        model.requestArchive(model.selectedMovies)
        #expect(model.archiveRequest == nil)

        // Any video of a movie stands for the movie, here its trailer.
        model.selection = [movie.children[1].id]
        #expect(model.selectedMovies.map(\.name) == ["Heat (1995)"])
        model.requestArchive(model.selectedMovies)
        let request = try #require(model.archiveRequest)
        #expect(request.movies.map(\.name) == ["Heat (1995)"])
        #expect(ArchiveSheet.obstacles(for: request.movies, in: model.archiveLibraries).isEmpty)

        model.archiveRequest = nil
        model.archive(request.movies, to: library)
        #expect(!model.canArchive(movie) && model.modifiableSelection.isEmpty, "the movie's files are busy until it has moved")
        #expect(model.activities.map(\.summary) == ["Archiving “Heat (1995)” to Films"])
        try await waitUntil { model.archiveJobs.isEmpty && model.files.count == 3 }

        let archived = folder.appendingPathComponent("Heat (1995)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: archived.path).sorted() == ["Heat (1995).mkv", "Heat (1995).nfo", "poster.jpg", "trailer.mkv"])
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(model.selection == [model.visibleRows[2].id], "the row that took the movie's place is selected")
        #expect(model.alert == nil)
        #expect(model.logEntries.last?.kind == .success)
        #expect(model.logEntries.last?.message == "Archived “Heat (1995)” to \(archived.path)")

        // The library lies inside the scanned folder here; what is in it must not be listed again.
        model.rescan()
        try await scene.settle(fileCount: 3)
    }

    @Test func aLibraryThatAlreadyHoldsTheMovieOrIsMissingCannotBeArchivedTo() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        let source = try scene.makeMovie("Heat (1995)")
        let taken = try scene.makeLibraryFolder("Movies")
        // The same movie under a name that differs only in case.
        try scene.tree.file("Archive/Movies/heat (1995)/heat.mkv", contents: "already archived")
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        model.addArchiveLibrary(name: "Movies", folder: taken)
        model.addArchiveLibrary(name: "Offline", folder: scene.tree.url.appendingPathComponent("Volumes/NAS/Movies"))
        model.addArchiveLibrary(name: "Free", folder: try scene.makeLibraryFolder("Documentaries"))
        try await scene.settle(fileCount: 5)
        let movie = try #require(model.visibleRows.first { $0.name == "Heat (1995)" })

        // The dialog says why, and does not offer those libraries.
        let obstacles = ArchiveSheet.obstacles(for: [movie], in: model.archiveLibraries)
        #expect(obstacles[model.archiveLibraries[0].id] == "“Heat (1995)” already exists in this library.")
        #expect(obstacles[model.archiveLibraries[1].id] == "The library's folder was not found.")
        #expect(obstacles[model.archiveLibraries[2].id] == nil)

        // Even if asked to, the move is refused, and the movie stays where it is and in the list.
        model.archive([movie], to: model.archiveLibraries[0])
        try await waitUntil { model.archiveJobs.isEmpty && model.alert != nil }
        #expect(model.alert?.title == "“Heat (1995)” could not be archived")
        #expect(try FileManager.default.contentsOfDirectory(atPath: source.path).sorted() == ["Heat (1995).mkv", "Heat (1995).nfo", "trailer.mkv"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: taken.appendingPathComponent("heat (1995)").path) == ["heat.mkv"])
        try await waitUntil { !model.isScanning }
        #expect(model.files.count == 5)

        model.alert = nil
        model.archive([movie], to: model.archiveLibraries[1])
        try await waitUntil { model.archiveJobs.isEmpty && model.alert != nil }
        #expect(!FileManager.default.fileExists(atPath: scene.tree.url.appendingPathComponent("Volumes").path), "a missing library is not created")
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func archiveLibrariesAreRememberedAndTheOldArchiveFolderBecomesThree() throws {
        let defaults = InMemoryDefaults()
        defaults.set("/Volumes/Media/Archive", forKey: "archiveFolderPath")
        let model = AppModel(defaults: defaults)
        defer { model.preview.player?.shutdown() }
        #expect(model.archiveLibraries.map(\.name) == ["Movies", "Documentaries", "TV Shows"])
        #expect(model.archiveLibraries.map(\.path) == [
            "/Volumes/Media/Archive/Movies", "/Volumes/Media/Archive/Documentaries", "/Volumes/Media/Archive/TV Shows",
        ])

        let scratch = try TemporaryDirectory()
        model.removeArchiveLibrary(model.archiveLibraries[1])
        model.addArchiveLibrary(name: "", folder: scratch.url)
        #expect(model.archiveLibraries.last?.name == scratch.url.lastPathComponent, "an empty name falls back to the folder's")
        model.addArchiveLibrary(name: "Again", folder: scratch.url)
        #expect(model.archiveLibraries.count == 3 && model.alert?.title == "That folder is already an archive library")

        let relaunched = AppModel(defaults: defaults)
        defer { relaunched.preview.player?.shutdown() }
        #expect(relaunched.archiveLibraries == model.archiveLibraries)
        #expect(relaunched.archiveLibraries.map(\.name) == ["Movies", "TV Shows", scratch.url.lastPathComponent])
    }

    @Test func typedFolderPathsAreAppliedOnlyWhenTheyNameAFolder() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model

        #expect(model.setMKVFolder(path: "  \(scene.tree.url.path)/ "))
        try await scene.settle(fileCount: 2)
        let folder = try #require(model.mkvFolder)

        #expect(!model.setMKVFolder(path: folder.appendingPathComponent("Beta (2019).mkv").path), "a file is not a folder")
        #expect(!model.setMKVFolder(path: "relative/path"))
        #expect(model.mkvFolder == folder)
        #expect(model.alert != nil)
    }

    @Test func refreshingMetadataReadsUnchangedFilesAgain() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 2)

        model.rescan()
        try await waitUntil { !model.isScanning }
        #expect(model.pendingMediaCount == 0, "an ordinary rescan keeps what it already knows")
        let reported = ActivityLog(model)
        model.refreshMetadata()
        #expect(model.pendingMediaCount == 2)
        #expect(model.activities.map(\.id) == ["scan"])
        #expect(model.activities.first?.fraction == nil, "listing a folder has no measurable progress")

        try await scene.settle(fileCount: 2)
        #expect(model.activities.isEmpty)
        // Once the folder has been listed, progress counts the files being read.
        let reading = reported.activities.filter { $0.id == "media" }
        #expect(reading.first?.summary == "Reading media info: 0 of 2 files")
        #expect(reading.first?.fraction == 0)
        #expect(reading.allSatisfy { ($0.fraction ?? -1) >= 0 && ($0.fraction ?? 2) <= 1 })
        #expect(model.visibleFiles.allSatisfy { $0.segmentTitle == "Tiny Fixture" })
    }

    @Test func archiveShortcutAsksWhereToArchiveTheSelectedMovie() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        model.trailerDisposal = FileDisposal(
            trash: { try FileManager.default.removeItem(at: $0) }, delete: { try FileManager.default.removeItem(at: $0) }
        )
        // A movie whose trailer has not been chosen yet: it has one candidate.
        try scene.makeMovie("Heat (1995)", with: ["clip.mkv"])
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 5)

        // Stands in for the main window; it is never shown.
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func press(_ key: String, modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
            model.handleKeyDown(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
            )))
        }

        #expect(try press("a"))
        #expect(model.archiveRequest == nil && model.alert == nil, "nothing is selected")

        let movie = try #require(model.visibleRows.first { $0.name == "Heat (1995)" })
        model.selection = [movie.id]
        // No trailer, no archiving: not from the key, and not if asked for directly either.
        #expect(!model.hasTrailer(movie) && !model.canRequestArchive([movie]))
        #expect(try press("a"))
        #expect(model.archiveRequest == nil)
        #expect(model.alert?.title == "“Heat (1995)” has no trailer yet")
        model.alert = nil
        model.archive([movie], to: ArchiveLibrary(name: "Anywhere", path: scene.tree.url.path))
        #expect(model.archiveJobs.isEmpty)

        // Once its trailer is chosen — even with the filter hiding it — the movie can be archived.
        model.requestTrailerSelection(try #require(movie.children[1].file))
        try await waitUntil { model.selectedFile?.filename == "trailer.mkv" && model.trailerChange == nil }
        try await waitUntil { !model.isScanning && model.pendingMediaCount == 0 }
        model.searchText = "Heat \\(1995\\)\\.mkv"
        let chosen = try #require(model.visibleRows.first { $0.name == "Heat (1995)" })
        #expect(chosen.children.map(\.name) == ["Heat (1995).mkv"])
        #expect(model.hasTrailer(chosen))
        model.searchText = ""
        model.selection = [chosen.id]
        #expect(try press("a"))
        #expect(model.archiveRequest == nil)
        #expect(model.alert?.title == "No archive library is set up")

        model.alert = nil
        model.addArchiveLibrary(name: "Movies", folder: try scene.makeLibraryFolder())
        #expect(try !press("a", modifiers: .command), "⌘A stays Select All")
        #expect(model.archiveRequest == nil)
        #expect(try press("a"))
        #expect(model.archiveRequest?.movies.map(\.name) == ["Heat (1995)"])

        // L shows and hides the log, which has kept what was done and what went wrong.
        #expect(!model.isLogVisible && model.logPlacement == .pane)
        #expect(try press("l"))
        #expect(model.isLogVisible)
        #expect(try press("l"))
        #expect(!model.isLogVisible)
        #expect(model.logEntries.map(\.kind).contains(.error))
        #expect(model.logEntries.contains { $0.message.hasPrefix("No archive library is set up.") })
        #expect(model.logEntries.contains { $0.message.hasPrefix("Added the archive library “Movies”") })
        #expect(model.logEntries.contains { $0.message.hasPrefix("Found 5 MKV files in ") })
    }

    @Test func archivingSeveralMoviesMovesThemOneAfterAnotherAndAQueuedOneCanBeCancelled() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        for name in ["Heat (1995)", "Ronin (1998)", "Solo (2018)"] {
            try scene.makeMovie(name)
        }
        let folder = try scene.makeLibraryFolder()
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        model.addArchiveLibrary(name: "Movies", folder: folder)
        try await scene.settle(fileCount: 9)
        let movies = model.visibleRows.filter { $0.kind == .movie }
        #expect(movies.map(\.name) == ["Heat (1995)", "Ronin (1998)", "Solo (2018)"])
        model.selection = Set(movies.map(\.id))
        #expect(model.selectedMovies == movies)

        model.archive(movies, to: model.archiveLibraries[0])
        #expect(!movies.contains(where: model.canArchive), "queued movies cannot be archived again")
        #expect(model.activities.map(\.summary) == ["Archiving 1 of 3 movies: “Heat (1995)” to Movies"])
        // The last one is taken back before its turn comes.
        model.cancelArchive(of: [movies[2]])
        try await waitUntil { model.archiveJobs.isEmpty }

        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Heat (1995)", "Ronin (1998)"])
        #expect(FileManager.default.fileExists(atPath: scene.tree.url.appendingPathComponent("Solo (2018)/Solo (2018).mkv").path))
        #expect(model.visibleRows.map(\.name) == ["Alpha S01E01.mkv", "Beta (2019).mkv", "Gamma S01E02.mkv", "Solo (2018)"])
        #expect(model.selection == [movies[2].id], "the movie that stayed is still selected")
        #expect(model.activities.isEmpty && model.alert == nil)
        #expect(model.logEntries.contains { $0.kind == .warning && $0.message.hasPrefix("Archiving “Solo (2018)” was cancelled") })
    }

    @Test func aTinyMediaManagerFolderIsGroupedUnderAHeader() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        let sub = scene.tree.url.appendingPathComponent("Sub")
        try scene.tree.file("Sub/Gamma S01E02.nfo")
        try FileManager.default.copyItem(
            at: sub.appendingPathComponent("Gamma S01E02.mkv"), to: sub.appendingPathComponent("clip.mkv")
        )
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 4)

        #expect(model.visibleRows.map(\.name) == ["Alpha S01E01.mkv", "Beta (2019).mkv", "Sub"])
        let header = model.visibleRows[2]
        #expect(header.kind == .movie)
        #expect(header.children.map(\.roleLabel) == ["Movie", "Trailer candidate"])
        #expect(model.visibleFiles.map(\.filename) == ["Alpha S01E01.mkv", "Beta (2019).mkv", "Gamma S01E02.mkv", "clip.mkv"])

        // The movie has a single version, so its row stands for that file in the inspector and the actions.
        model.selection = [header.id]
        #expect(model.selectedFile?.filename == "Gamma S01E02.mkv")
        #expect(model.selectedFiles.map(\.filename) == ["Gamma S01E02.mkv"])
        #expect(model.selectedHeader?.name == "Sub")
        model.selection = [header.id, model.visibleRows[0].id]
        #expect(model.selectedFiles.map(\.filename) == ["Alpha S01E01.mkv", "Gamma S01E02.mkv"])

        // X opens the selected movie and closes it again.
        model.selection = [header.id]
        model.toggleExpansion(of: model.selection)
        #expect(model.expandedRows == [header.id])
        model.toggleExpansion(of: model.selection)
        #expect(model.expandedRows.isEmpty)
        // From a video inside, it closes the movie and the selection moves to the movie's row.
        model.expandedRows = [header.id]
        model.selection = [header.children[1].id]
        model.toggleExpansion(of: model.selection)
        #expect(model.expandedRows.isEmpty && model.selection == [header.id])
        // A video that is in no movie has nothing to open.
        model.toggleExpansion(of: [model.visibleRows[0].id])
        #expect(model.expandedRows.isEmpty)

        // Shift-X opens everything, and closes everything once it is all open.
        model.toggleExpansionOfAllRows()
        #expect(model.expandedRows == [header.id])
        model.selection = [header.children[0].id]
        model.toggleExpansionOfAllRows()
        #expect(model.expandedRows.isEmpty && model.selection == [header.id])

        // Filtering keeps a video under its movie even when the movie's own file is filtered out.
        model.searchText = "clip"
        #expect(model.visibleRows.map(\.name) == ["Sub"])
        #expect(model.visibleRows.first?.children.map(\.roleLabel) == ["Trailer candidate"])
        #expect(model.selection == [header.id])

        // With a second version there is no one file for the movie's row to stand for.
        model.searchText = ""
        try scene.tree.file("Sub/Gamma Extended.nfo")
        try FileManager.default.copyItem(
            at: sub.appendingPathComponent("Gamma S01E02.mkv"), to: sub.appendingPathComponent("Gamma Extended.mkv")
        )
        model.rescan()
        try await scene.settle(fileCount: 5)
        model.selection = [header.id]
        #expect(model.selectedHeader?.contentsSummary == "2 versions")
        #expect(model.selectedFiles.isEmpty && model.selectedFile == nil)
    }

    @Test func theNKeyOpensTheNFOOfEachSelectedVideoThatHasOne() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        var opened: [[String]] = []
        model.openNFOFiles = { files, _ in opened.append(files.map(\.lastPathComponent)) }
        let sub = scene.tree.url.appendingPathComponent("Sub")
        let nfo = try scene.tree.file("Sub/Gamma S01E02.NFO")
        try FileManager.default.copyItem(
            at: sub.appendingPathComponent("Gamma S01E02.mkv"), to: sub.appendingPathComponent("clip.mkv")
        )
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 4)

        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func pressN() throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "n", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 0
            ))
            #expect(model.handleKeyDown(event))
        }

        // The movie's row stands for its one version; the NFO is opened under the name it really has.
        let movie = model.visibleRows[2]
        model.selection = [movie.id]
        try pressN()
        #expect(opened == [["Gamma S01E02.NFO"]])

        // A video without an NFO has nothing to edit, alone or among others.
        model.selection = [movie.children[1].id]
        try pressN()
        #expect(opened.count == 1)
        model.selection = Set(model.visibleFiles.map(\.id))
        try pressN()
        #expect(opened == [["Gamma S01E02.NFO"], ["Gamma S01E02.NFO"]])

        // An NFO deleted since the scan is reported rather than handed to an editor.
        try FileManager.default.removeItem(at: nfo)
        model.selection = [movie.id]
        try pressN()
        #expect(opened.count == 2)
        #expect(model.alert?.title == "The NFO of “Gamma S01E02.mkv” could not be found")
        try await waitUntil { !model.isScanning && model.visibleRows.count == 4 }
        #expect(model.files.filter(\.hasNFO).isEmpty, "the list no longer shows a movie")
    }

    @Test func selectingATrailerCandidateMakesItTheTrailerAndRemovesTheOthersOnceConfirmed() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        // The test's files are deleted in place rather than sent to the real Trash.
        model.trailerDisposal = FileDisposal(
            trash: { try FileManager.default.removeItem(at: $0) }, delete: { try FileManager.default.removeItem(at: $0) }
        )
        let sub = scene.tree.url.appendingPathComponent("Sub")
        try scene.tree.file("Sub/Gamma S01E02.nfo")
        try FileManager.default.createDirectory(at: sub.appendingPathComponent("trailers"), withIntermediateDirectories: true)
        for name in ["clip.mkv", "trailer.mkv", "trailers/other.mkv"] {
            try FileManager.default.copyItem(at: sub.appendingPathComponent("Gamma S01E02.mkv"), to: sub.appendingPathComponent(name))
        }
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 6)

        let movie = model.visibleRows[2]
        #expect(movie.children.map(\.roleLabel) == ["Movie", "Trailer", "Trailer candidate", "Trailer candidate"])
        let clip = try #require(movie.children[2].file)
        #expect(clip.filename == "clip.mkv")
        // Only a movie's trailer candidates can be chosen.
        #expect(model.movie(withCandidate: clip)?.name == "Sub")
        #expect(movie.children.prefix(2).compactMap(\.file).allSatisfy { model.movie(withCandidate: $0) == nil })
        #expect(model.movie(withCandidate: try #require(model.visibleRows[0].file)) == nil)

        // T asks about the selected candidate, and does nothing for any other video.
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func pressT() throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "t", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 0
            ))
            #expect(model.handleKeyDown(event))
        }
        model.selection = [movie.children[0].id]
        try pressT()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.trailerRequest == nil)
        model.selection = [clip.id]
        try pressT()
        try await waitUntil { model.trailerRequest != nil }
        let request = try #require(model.trailerRequest)
        #expect(request.title == "Make “clip.mkv” the trailer of “Sub”?")
        #expect(request.message.contains("The current trailer is removed:\n• trailer.mkv"))
        #expect(request.message.contains("The other trailer candidate is removed:\n• trailers/other.mkv"))
        // Nothing is touched before the confirmation.
        #expect(try FileManager.default.subpathsOfDirectory(atPath: sub.path).count == 6)

        model.trailerRequest = nil
        model.selectTrailer(request)
        #expect(!model.canModify(clip))
        #expect(model.activities.map(\.summary) == ["Setting the trailer of “Sub”"])
        try await waitUntil { model.trailerChange == nil }

        // The new trailer is selected at once, as the same file under its new name.
        #expect(model.selectedFile?.filename == "trailer.mkv")
        #expect(model.selectedFile?.segmentTitle == "Tiny Fixture")
        #expect(model.selectedFile.flatMap(model.placement(of:))?.row.roleLabel == "Trailer")
        try await waitUntil { !model.isScanning && model.pendingMediaCount == 0 }
        #expect(model.visibleRows[2].children.map(\.name) == ["Gamma S01E02.mkv", "trailer.mkv"])
        #expect(model.visibleRows[2].children.map(\.roleLabel) == ["Movie", "Trailer"])
        #expect(model.selectedFile?.filename == "trailer.mkv")
        #expect(model.alert == nil)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: sub.path).sorted() == ["Gamma S01E02.mkv", "Gamma S01E02.nfo", "trailer.mkv"])
        // The rest of the library is as it was.
        #expect(model.files.map(\.filename).sorted() == ["Alpha S01E01.mkv", "Beta (2019).mkv", "Gamma S01E02.mkv", "trailer.mkv"])
    }

    @Test func aTrailerChoiceThatRemovesNothingNeedsNoConfirmation() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        model.trailerDisposal = FileDisposal(
            trash: { try FileManager.default.removeItem(at: $0) }, delete: { try FileManager.default.removeItem(at: $0) }
        )
        // The movie's only candidate, and no trailer yet.
        let sub = scene.tree.url.appendingPathComponent("Sub")
        try scene.tree.file("Sub/Gamma S01E02.nfo")
        try FileManager.default.createDirectory(at: sub.appendingPathComponent("trailers"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: sub.appendingPathComponent("Gamma S01E02.mkv"), to: sub.appendingPathComponent("trailers/clip.mkv")
        )
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 4)
        let clip = try #require(model.visibleRows[2].children[1].file)

        model.requestTrailerSelection(clip)
        try await waitUntil { model.selectedFile?.filename == "trailer.mkv" && model.trailerChange == nil }
        #expect(model.trailerRequest == nil, "no dialog was put up")
        try await waitUntil { !model.isScanning && model.pendingMediaCount == 0 }
        #expect(model.visibleRows[2].children.map(\.roleLabel) == ["Movie", "Trailer"])
        #expect(try FileManager.default.subpathsOfDirectory(atPath: sub.path).sorted() == ["Gamma S01E02.mkv", "Gamma S01E02.nfo", "trailer.mkv"])
        #expect(model.alert == nil)
    }

    @Test func draggingTheDockedLogsEdgeResizesItWithinTheWindow() {
        // Up makes it taller, down shorter; never shorter than its header and a line, nor taller than the window allows.
        #expect(LogPaneResizer.height(from: 200, draggedBy: -120, tallest: 500) == 320)
        #expect(LogPaneResizer.height(from: 200, draggedBy: 60, tallest: 500) == 140)
        #expect(LogPaneResizer.height(from: 200, draggedBy: 400, tallest: 500) == LogPaneResizer.shortest)
        #expect(LogPaneResizer.height(from: 200, draggedBy: -900, tallest: 500) == 500)
        #expect(LogPaneResizer.height(from: 200, draggedBy: -900, tallest: 20) == LogPaneResizer.shortest)
    }

    @Test func theFolderMenuShowsIncludeSubfoldersAsASwitch() throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        let menu = FolderOptionsMenu.make(for: model)
        let item = try #require(menu.items.first?.view as? SwitchMenuItemView)
        #expect(menu.items.count == 2 && !item.isOn)

        // A click on the label turns it on…
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        item.mouseUp(with: click)
        #expect(model.isRecursive && item.isOn)
        // …and a click on the switch itself turns it off again.
        func switches(in view: NSView) -> [NSSwitch] {
            ((view as? NSSwitch).map { [$0] } ?? []) + view.subviews.flatMap(switches)
        }
        try #require(switches(in: item).first).performClick(nil)
        #expect(!model.isRecursive && !item.isOn)

        model.isRecursive = true
        #expect((FolderOptionsMenu.make(for: model).items.first?.view as? SwitchMenuItemView)?.isOn == true)

        // The second switch is "Has trailers", off until asked for.
        let hasTrailers = try #require(menu.items.last?.view as? SwitchMenuItemView)
        #expect(!hasTrailers.isOn && !model.showsOnlyMoviesWithTrailers)
        hasTrailers.mouseUp(with: click)
        #expect(model.showsOnlyMoviesWithTrailers && hasTrailers.isOn)
        #expect(model.isRecursive, "the other switch is not affected")
    }

    @Test func hasTrailersListsOnlyTheMoviesWithATrailerOrACandidate() async throws {
        let scene = try Scene()
        defer { scene.tearDown() }
        let model = scene.model
        let sub = scene.tree.url.appendingPathComponent("Sub")
        // "Sub" is a movie with a trailer candidate; "Solo" is a movie with neither.
        try scene.tree.file("Sub/Gamma S01E02.nfo")
        try FileManager.default.copyItem(at: sub.appendingPathComponent("Gamma S01E02.mkv"), to: sub.appendingPathComponent("clip.mkv"))
        try FileManager.default.createDirectory(at: scene.tree.url.appendingPathComponent("Solo"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: sub.appendingPathComponent("Gamma S01E02.mkv"), to: scene.tree.url.appendingPathComponent("Solo/Solo.mkv")
        )
        try scene.tree.file("Solo/Solo.nfo")
        model.isRecursive = true
        model.mkvFolder = scene.tree.url
        try await scene.settle(fileCount: 5)
        #expect(model.visibleRows.map(\.name) == ["Alpha S01E01.mkv", "Beta (2019).mkv", "Solo", "Sub"])
        model.selection = [model.visibleRows[0].id]

        model.showsOnlyMoviesWithTrailers = true
        #expect(model.visibleRows.map(\.name) == ["Sub"])
        #expect(model.visibleFiles.map(\.filename) == ["Gamma S01E02.mkv", "clip.mkv"])
        #expect(model.selection.isEmpty, "a row that is no longer listed does not stay selected")

        // The movie counts as having trailers even while the search hides them.
        model.searchText = "gamma"
        #expect(model.visibleRows.map(\.name) == ["Sub"])
        #expect(model.visibleFiles.map(\.filename) == ["Gamma S01E02.mkv"])
        model.searchText = "solo"
        #expect(model.visibleRows.isEmpty)
        model.searchText = ""

        // The setting is remembered, and turning it off lists everything again.
        let relaunched = scene.makeSecondModel()
        defer { relaunched.preview.player?.shutdown() }
        #expect(relaunched.showsOnlyMoviesWithTrailers)
        model.showsOnlyMoviesWithTrailers = false
        #expect(model.visibleRows.count == 4)
    }

    @Test func savedSearchesPersistAcrossLaunches() throws {
        let scene = try Scene()
        defer { scene.tearDown() }

        scene.model.searchText = #"\.2160p\."#
        scene.model.saveCurrentSearch()
        scene.model.saveCurrentSearch()
        scene.model.searchText = "("
        scene.model.saveCurrentSearch()

        let relaunched = scene.makeSecondModel()
        defer { relaunched.preview.player?.shutdown() }
        #expect(relaunched.savedSearches == [#"\.2160p\."#])
    }
}
