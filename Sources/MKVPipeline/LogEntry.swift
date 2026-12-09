import Foundation

/// One line of the session's log of operations.
struct LogEntry: Identifiable, Equatable {
    enum Kind {
        case info, success, warning, error
    }

    let id = UUID()
    let date: Date
    let kind: Kind
    let message: String
}

/// Where the log viewer is shown.
enum LogPlacement: String {
    /// A pane that slides up from the bottom of the main window.
    case pane
    /// A window of its own.
    case window
}
