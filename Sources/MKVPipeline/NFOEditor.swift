import AppKit
import UniformTypeIdentifiers

/// Opens NFO files for editing.
enum NFOEditor {
    /// The application set to open this file. Many Macs have none for NFO files, which are XML
    /// text, so the one that opens plain text stands in.
    @MainActor static func application(for file: URL) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: file) ?? NSWorkspace.shared.urlForApplication(toOpen: .plainText)
    }

    @MainActor static func open(_ files: [URL], onFailure: @escaping @MainActor (String) -> Void) {
        guard let first = files.first else { return }
        guard let application = application(for: first) else {
            onFailure("No application is set to open NFO files or plain text.")
            return
        }
        NSWorkspace.shared.open(files, withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in onFailure(message) }
        }
    }
}
