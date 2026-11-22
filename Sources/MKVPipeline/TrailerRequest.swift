import Foundation
import MKVPipelineCore

/// A choice of trailer and what it will do. One that removes files waits to be confirmed, with
/// those files spelled out.
struct TrailerRequest: Identifiable {
    let id = UUID()
    let movieName: String
    let plan: TrailerSelectionPlan

    var title: String {
        "Make “\(plan.candidate.lastPathComponent)” the trailer of “\(movieName)”?"
    }

    var message: String {
        var paragraphs = ["It is moved to “\(movieName)/\(TrailerSelection.trailerName)”."]
        if !plan.currentTrailers.isEmpty {
            paragraphs.append(list(
                plan.currentTrailers, one: "The current trailer is removed:", several: "The %d current trailers are removed:"
            ))
        }
        if !plan.otherCandidates.isEmpty {
            paragraphs.append(list(
                plan.otherCandidates, one: "The other trailer candidate is removed:",
                several: "The %d other trailer candidates are removed:"
            ))
        }
        paragraphs.append(
            "Removed files go to the Trash, or are deleted permanently if this volume has no Trash. "
                + "Nothing outside “\(movieName)” is touched."
        )
        if !plan.kept.isEmpty {
            paragraphs.append(list(plan.kept, one: "Kept, because it has an NFO:", several: "Kept, because they have an NFO:"))
        }
        return paragraphs.joined(separator: "\n\n")
    }

    /// A heading and the files' paths within the movie's folder, one per line.
    private func list(_ files: [URL], one: String, several: String) -> String {
        let limit = 12
        var lines = [files.count == 1 ? one : String(format: several, files.count)]
        lines += files.prefix(limit).map { "• " + $0.path.dropFirst(plan.movieFolder.path.count + 1) }
        if files.count > limit { lines.append("… and \(files.count - limit) more") }
        return lines.joined(separator: "\n")
    }
}
