import Foundation
import Testing
@testable import MKVPipelineCore

@Suite struct LibraryGroupingTests {
    private func file(_ path: String, nfo: Bool = false) -> MKVFile {
        MKVFile(url: URL(fileURLWithPath: "/library/\(path)"), relativePath: path, fileSize: 10, hasNFO: nfo)
    }

    @Test func groupsAMovieFolderAndLabelsEachVideo() {
        let rows = LibraryGrouping.rows(for: [
            file("Heat (1995)/Heat (1995).mkv", nfo: true),
            file("Heat (1995)/Heat (1995) Extended.mkv", nfo: true),
            file("Heat (1995)/trailer.mkv"),
            file("Heat (1995)/some clip.mkv"),
            file("Heat (1995)/trailers/teaser.mkv"),
            file("Heat (1995)/extras/Making of.mkv"),
            file("Alien (1979)/Alien (1979).mkv", nfo: true),
            file("Alien (1979)/Alien (1979)-trailer.mkv"),
            file("loose rip.mkv"),
        ])

        #expect(rows.map(\.name) == ["Heat (1995)", "Alien (1979)", "loose rip.mkv"])
        #expect(rows.map(\.kind) == [.movie, .movie, .file])

        let heat = rows[0]
        #expect(heat.id == "folder:/library/Heat (1995)")
        #expect(heat.children.map(\.roleLabel) == ["Version", "Version", "Trailer", "Trailer candidate", "Trailer candidate", "extras"])
        #expect(heat.children.suffix(4).map(\.name) == ["trailer.mkv", "some clip.mkv", "teaser.mkv", "Making of.mkv"])
        #expect(heat.fileSize == 60)
        #expect(heat.files.count == 6)

        #expect(rows[1].children.map(\.roleLabel) == ["Movie", "Trailer"])
        #expect(rows[2].file != nil && rows[2].roleLabel == nil)

        // Trailers are summed up apart from the rest of what a movie holds.
        #expect(rows.map(\.contentsSummary) == ["2 versions · 1 other", "", ""])
        #expect(rows.map(\.trailerSummary) == ["Trailer · 2 candidates", "Trailer", ""])
        // Only a movie with a single version can be stood for by that file.
        #expect(heat.soleVersion == nil)
        #expect(rows[1].soleVersion?.filename == "Alien (1979).mkv")
    }

    @Test func aMovieWithOneVersionTakesItsVideoColumnsFromThatVersion() {
        func video(_ path: String, nfo: Bool = false, title: String, width: Int, languages: [String]) -> MKVFile {
            var video = file(path, nfo: nfo)
            video.media = .loaded(MediaDetails(
                segmentTitle: title, video: VideoTrack(width: width, height: width * 9 / 16),
                audioTracks: languages.enumerated().map { AudioTrack(id: $0.offset, language: $0.element) }
            ))
            return video
        }
        let rows = LibraryGrouping.rows(for: [
            video("Solo/Solo.mkv", nfo: true, title: "Solo", width: 1280, languages: ["en", "fr"]),
            // A trailer of higher resolution does not speak for the movie.
            video("Solo/trailer.mkv", title: "Solo trailer", width: 3840, languages: ["en"]),
            video("Twice/Twice.mkv", nfo: true, title: "Twice", width: 1920, languages: ["en"]),
            video("Twice/Twice Extended.mkv", nfo: true, title: "Twice extended", width: 3840, languages: ["de"]),
        ])
        let solo = rows[0], twice = rows[1]

        #expect(solo.detailFile?.filename == "Solo.mkv" && !solo.hasSeveralVersions)
        #expect(solo.segmentTitle == "Solo")
        #expect(solo.resolutionPixels == 1280 * 720)
        #expect(solo.audioSummary == solo.children[0].audioSummary && !solo.audioSummary.isEmpty)

        #expect(twice.detailFile == nil && twice.hasSeveralVersions)
        #expect(twice.segmentTitle == "" && twice.audioSummary == "")
        // A video's own row is unchanged.
        #expect(solo.children[1].segmentTitle == "Solo trailer")
    }

    @Test func flagsTrailersAndCandidatesLessThanAThousandPixelsWide() {
        func video(_ path: String, nfo: Bool = false, width: Int?) -> MKVFile {
            var video = file(path, nfo: nfo)
            if let width { video.media = .loaded(MediaDetails(video: VideoTrack(width: width, height: width * 9 / 16))) }
            return video
        }
        let rows = LibraryGrouping.rows(for: [
            // A small movie file is not a trailer and is not flagged.
            video("Low/Low.mkv", nfo: true, width: 640),
            video("Low/trailer.mkv", width: 999),
            video("Low/clip.mkv", width: 1000),
            video("Low/trailers/small.mkv", width: 640),
            // Not read yet: nothing is known against it.
            video("Low/trailers/unread.mkv", width: nil),
            video("Fine/Fine.mkv", nfo: true, width: 1920),
            video("Fine/trailer.mkv", width: 1280),
            video("loose.mkv", width: 320),
        ])
        let low = rows[0]
        #expect(low.children.map(\.name) == ["Low.mkv", "trailer.mkv", "clip.mkv", "small.mkv", "unread.mkv"])
        #expect(low.children.map(\.isLowResolutionTrailer) == [false, true, false, true, false])
        #expect(low.lowResolutionTrailers.map(\.name) == ["trailer.mkv", "small.mkv"])
        // The column gives each trailer's and candidate's dimensions, and those of a movie's one trailer.
        #expect(low.children.map(\.trailerColumnText) == ["", "999×561", "1000×562", "640×360", ""])
        #expect(low.trailerColumnText == "999×561 · 3 candidates")
        #expect(low.trailerSummary == "Trailer · 3 candidates")
        // The two halves are told apart, so each can carry its own sign.
        #expect(low.trailerDimensions == "999×561" && low.candidatesText == "3 candidates")
        #expect(rows[1].trailerDimensions == "1280×720" && rows[1].candidatesText == nil)
        #expect(rows[2].trailerDimensions == nil && rows[2].candidatesText == nil)
        #expect(rows[1].trailerColumnText == "1280×720")
        #expect(rows[2].trailerColumnText == "")
        #expect(rows[1].lowResolutionTrailers.isEmpty)
        #expect(!rows[2].isLowResolutionTrailer && rows[2].lowResolutionTrailers.isEmpty)
    }

    @Test func theTrailerColumnTellsMoviesWithAndWithoutTrailersApart() {
        let rows = LibraryGrouping.rows(for: [
            file("Named/Named.mkv", nfo: true),
            file("Named/Named-trailer.mkv"),
            file("Named/trailers/Named-trailer.mkv"),
            file("Maybe/Maybe.mkv", nfo: true),
            file("Maybe/clip.mkv"),
            file("None/None.mkv", nfo: true),
            file("loose.mkv"),
        ])
        #expect(rows.map(\.trailerSummary) == ["2 trailers", "1 candidate", "No trailer", ""])
        #expect(rows.map(\.hasTrailer) == [true, false, false, false])
        #expect(rows.sorted { $0.trailerSortKey < $1.trailerSortKey }.map(\.name) == ["loose.mkv", "None", "Maybe", "Named"])
    }

    @Test func groupsAShowBySeasonFolder() {
        let rows = LibraryGrouping.rows(for: [
            file("Severance/Season 02/Severance S02E01.mkv", nfo: true),
            file("Severance/Season 02/sample.mkv"),
            file("Severance/Season 01/Severance S01E02.mkv", nfo: true),
            file("Severance/Season 01/Severance S01E01.mkv", nfo: true),
            file("Severance/trailers/promo.mkv"),
            file("Severance/teaser.mkv"),
            file("Severance/trailer.mkv"),
        ], tvShowFolders: ["Severance"])

        #expect(rows.count == 1)
        let show = rows[0]
        #expect(show.kind == .show && show.name == "Severance")
        #expect(show.children.map(\.name) == ["Season 01", "Season 02", "trailers", "trailer.mkv", "teaser.mkv"])
        #expect(show.children.prefix(3).map(\.kind) == [.folder, .folder, .folder])
        #expect(show.children[0].children.map(\.name) == ["Severance S01E01.mkv", "Severance S01E02.mkv"])
        #expect(show.children[1].children.map(\.roleLabel) == ["Episode", nil])
        #expect(show.children[2].children.map(\.roleLabel) == ["Trailer candidate"])
        #expect(show.children.suffix(2).map(\.roleLabel) == ["Trailer", "Trailer candidate"])
        #expect(show.allIDs.contains("folder:/library/Severance/Season 01"))
        #expect(show.contentsSummary == "2 seasons · 3 episodes · 1 other")
        #expect(show.trailerSummary == "Trailer · 2 candidates")
        #expect(show.children[0].contentsSummary == "2 episodes" && show.children[0].trailerSummary == "")
        #expect(show.soleVersion == nil)
        #expect(show.files.count == 7)
    }

    @Test func foldersWithoutNFOFilesStayFlat() {
        let rows = LibraryGrouping.rows(for: [file("Rips/title_t00.mkv"), file("Rips/trailer.mkv"), file("b.mkv")])
        #expect(rows.map(\.kind) == [.file, .file, .file])
        #expect(rows.allSatisfy { $0.roleLabel == nil })
    }
}
