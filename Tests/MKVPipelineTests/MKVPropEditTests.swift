import Foundation
import Testing
@testable import MKVPipeline
@testable import MKVPipelineCore

/// These need MKVToolNix's mkvpropedit (MKVToolNix.app or Homebrew) and are skipped without it.
@Suite(.enabled(if: MKVPropEdit.locateTool() != nil))
struct MKVPropEditTests {
    private func copyOfFixture(in directory: TemporaryDirectory, named name: String = "film.mkv") throws -> URL {
        let fixture = try #require(Bundle.module.url(forResource: "tiny", withExtension: "mkv", subdirectory: "Fixtures"))
        let file = directory.url.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixture, to: file)
        return file
    }

    private func title(of file: URL) -> String? {
        guard case .loaded(let details) = MediaInfoReader.read(file) else { return nil }
        return details.segmentTitle
    }

    @Test func writesReplacesAndRemovesTheSegmentTitle() throws {
        let directory = try TemporaryDirectory()
        let file = try copyOfFixture(in: directory, named: "Ünï film.mkv")
        let tool = try #require(MKVPropEdit.locateTool())

        try MKVPropEdit.setSegmentTitle("Amélie = 日本語 ✓ --set title=x", of: file, tool: tool)
        #expect(title(of: file) == "Amélie = 日本語 ✓ --set title=x")

        try MKVPropEdit.setSegmentTitle("", of: file, tool: tool)
        #expect(title(of: file) == nil)
        // The rest of the file is untouched.
        guard case .loaded(let details) = MediaInfoReader.read(file) else {
            Issue.record("the edited file no longer reads as Matroska")
            return
        }
        #expect(details.audioTracks.map(\.language) == ["en", "de"])
        #expect(details.video?.width == 64)
    }

    @Test func renamesOneAudioTrackAndLeavesTheRestOfTheFileAlone() throws {
        let directory = try TemporaryDirectory()
        let file = try copyOfFixture(in: directory, named: "Ünï film.mkv")
        let tool = try #require(MKVPropEdit.locateTool())
        func audioTracks() -> [AudioTrack] {
            guard case .loaded(let details) = MediaInfoReader.read(file) else { return [] }
            return details.audioTracks
        }
        // The audio tracks are the file's second and third tracks; the first is the video.
        #expect(audioTracks().map(\.trackNumber) == [2, 3])
        #expect(audioTracks().map(\.title) == ["Main", nil])

        // Too long to fit in place, so mkvpropedit moves the track headers to the end of the file.
        try MKVPropEdit.setTrackName("Kommentar = 日本語 ✓ --set name=x", ofTrackNumber: 3, in: file, tool: tool)
        #expect(audioTracks().map(\.title) == ["Main", "Kommentar = 日本語 ✓ --set name=x"])

        try MKVPropEdit.setTrackName("", ofTrackNumber: 2, in: file, tool: tool)
        #expect(audioTracks().map(\.title) == [nil, "Kommentar = 日本語 ✓ --set name=x"])
        #expect(audioTracks().map(\.language) == ["en", "de"])
        #expect(title(of: file) == "Tiny Fixture")

        #expect(throws: MKVPropEditError.self) {
            try MKVPropEdit.setTrackName("x", ofTrackNumber: 9, in: file, tool: tool)
        }
    }

    @Test func reportsWhyAFileCouldNotBeEdited() throws {
        let directory = try TemporaryDirectory()
        let garbage = try directory.file("garbage.mkv", contents: String(repeating: "not matroska ", count: 300))
        let tool = try #require(MKVPropEdit.locateTool())

        #expect {
            try MKVPropEdit.setSegmentTitle("x", of: garbage, tool: tool)
        } throws: { error in
            (error as? MKVPropEditError).map { "\($0.localizedDescription)".contains("not a Matroska file") } ?? false
        }
    }

    /// As after editing in MKVToolNix on a drive whose modification dates lag behind.
    @MainActor @Test func reloadingAFileShowsAnOutsideEditThatItsDatesDoNotReveal() async throws {
        let directory = try TemporaryDirectory()
        let file = try copyOfFixture(in: directory)
        let tool = try #require(MKVPropEdit.locateTool())
        let model = AppModel(defaults: InMemoryDefaults())
        defer { model.preview.player?.shutdown() }
        model.mkvFolder = directory.url
        try await waitUntil { !model.isScanning && model.files.count == 1 && model.pendingMediaCount == 0 }
        let entry = try #require(model.files.first)
        model.selection = [entry.id]

        try MKVPropEdit.setSegmentTitle("Changed Outside", of: file, tool: tool)
        try FileManager.default.setAttributes([.modificationDate: try #require(entry.modified)], ofItemAtPath: file.path)

        model.reloadMedia(of: [entry.id])
        #expect(model.pendingMediaCount == 0, "the old values stay up while the file is read")
        try await waitUntil { model.selectedFile?.segmentTitle == "Changed Outside" }
        #expect(model.visibleRows.first?.segmentTitle == "Changed Outside")
    }

    @MainActor @Test func editingATitleInTheAppUpdatesTheFileAndTheList() async throws {
        let directory = try TemporaryDirectory()
        let file = try copyOfFixture(in: directory)
        _ = try copyOfFixture(in: directory, named: "other.mkv")
        let model = AppModel(defaults: InMemoryDefaults())
        defer { model.preview.player?.shutdown() }
        model.mkvFolder = directory.url
        try await waitUntil { !model.isScanning && model.files.count == 2 && model.pendingMediaCount == 0 }
        let entry = try #require(model.visibleFiles.first { $0.filename == "film.mkv" })
        model.selection = [entry.id]

        model.setSegmentTitle("  Renamed Here  ", for: entry)
        #expect(!model.canModify(entry), "no archiving or second edit while the file is being written")
        #expect(model.activities.map(\.summary) == ["Updating the title of “film.mkv”"])

        try await waitUntil { model.titleWrites.isEmpty }
        #expect(model.selectedFile?.segmentTitle == "Renamed Here", "up to date the moment the write is reported done")
        #expect(model.visibleRows.first { $0.name == "film.mkv" }?.segmentTitle == "Renamed Here")
        #expect(title(of: file) == "Renamed Here")
        #expect(model.files.first { $0.filename == "other.mkv" }?.segmentTitle == "Tiny Fixture")
        #expect(model.alert == nil)

        let onDisk = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(model.selectedFile?.modified == onDisk, "the modified date shown is the file's new one")

        // Saving an unchanged title does nothing.
        let current = try #require(model.selectedFile)
        model.setSegmentTitle("Renamed Here", for: current)
        #expect(model.titleWrites.isEmpty)
    }

    @MainActor @Test func renamingAnAudioTrackInTheAppUpdatesTheFileAndTheList() async throws {
        let directory = try TemporaryDirectory()
        let file = try copyOfFixture(in: directory)
        let model = AppModel(defaults: InMemoryDefaults())
        defer { model.preview.player?.shutdown() }
        model.mkvFolder = directory.url
        try await waitUntil { !model.isScanning && model.files.count == 1 && model.pendingMediaCount == 0 }
        let entry = try #require(model.files.first)
        model.selection = [entry.id]
        let tracks = try #require(entry.details?.audioTracks)

        model.setName("  Deutsch  ", of: tracks[1], in: entry)
        #expect(model.titleWrites == [entry.id: .audioTrack(1)])
        #expect(!model.canModify(entry), "no archiving or second edit while the file is being written")
        #expect(model.activities.map(\.summary) == ["Renaming an audio track of “film.mkv”"])

        try await waitUntil { model.titleWrites.isEmpty }
        #expect(model.selectedFile?.details?.audioTracks.map(\.title) == ["Main", "Deutsch"])
        #expect(model.selectedFile?.segmentTitle == "Tiny Fixture")
        #expect(model.alert == nil)

        // An empty name removes it, and saving an unchanged name does nothing.
        let renamed = try #require(model.selectedFile)
        model.setName("Deutsch", of: try #require(renamed.details?.audioTracks[1]), in: renamed)
        #expect(model.titleWrites.isEmpty)
        model.setName("", of: try #require(renamed.details?.audioTracks[0]), in: renamed)
        try await waitUntil { model.titleWrites.isEmpty }
        guard case .loaded(let onDisk) = MediaInfoReader.read(file) else {
            Issue.record("the edited file no longer reads as Matroska")
            return
        }
        #expect(onDisk.audioTracks.map(\.title) == [nil, "Deutsch"])
        #expect(model.selectedFile?.details?.audioTracks.map(\.title) == [nil, "Deutsch"])
    }
}
