import AppKit
import MKVPipelineCore
import SwiftUI

@main
struct MKVPipelineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // Only the app itself is pointed at the real cache, in the user's Application Support folder.
    @LocalState private var model = AppModel(mediaCacheFile: MediaCache.defaultFile)

    var body: some Scene {
        Window("MKV Pipeline", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 1000, minHeight: 540)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    // Picks up changes made elsewhere, e.g. a title edited in MKVToolNix.
                    model.refreshAfterActivation()
                }
        }
        .defaultSize(width: 1280, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose MKV folder…") { model.chooseMKVFolder() }
                    .keyboardShortcut("o")
                Button("Add archive library…") { model.chooseArchiveLibraryFolder() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button("Refresh") { model.refreshMetadata() }
                    .keyboardShortcut("r")
                    .disabled(model.mkvFolder == nil)
            }
            CommandGroup(after: .textEditing) {
                Button("Filter files") { model.focusSearch() }
                    .keyboardShortcut("f")
            }
            CommandGroup(before: .toolbar) {
                Button(model.isLogVisible ? "Hide log" : "Show log") { model.toggleLog() }
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard shortcuts") { model.isShowingShortcuts.toggle() }
            }
            CommandMenu("MKV") {
                Button("Open") { model.open(model.selectedFiles) }
                    .disabled(model.selection.isEmpty)
                Button("Preview") { model.openPreview() }
                    .keyboardShortcut("y")
                Button("Select trailer…") {
                    if let file = model.selectedFile { model.requestTrailerSelection(file) }
                }
                .disabled(model.selectedFile.flatMap(model.movie(withCandidate:)) == nil)
                Button("Edit MKV headers") { model.editHeaders(model.modifiableSelection) }
                    .keyboardShortcut("e")
                    .disabled(model.modifiableSelection.isEmpty)
                Button("Edit NFO") { model.editNFO(model.selectedFiles) }
                    .disabled(!model.selectedFiles.contains(where: \.hasNFO))
                Button("Archive…") { model.requestArchive(model.selectedMovies) }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(!model.canRequestArchive(model.selectedMovies))
                Divider()
                Button("Show in Finder") { model.revealInFinder(model.selectedFiles) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.selection.isEmpty)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Lets `swift run` behave like the bundled app: Dock icon, menu bar, key window.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
