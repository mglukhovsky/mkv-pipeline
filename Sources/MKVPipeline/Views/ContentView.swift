import MKVPipelineCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    // Stored under its original key so the setting survives the pane's renaming.
    @AppStorage("sidebarVisible") private var isInspectorVisible = true
    @FocusState private var isFileListFocused: Bool
    /// Height of the log when it is docked at the bottom; dragging its top edge changes it.
    @AppStorage("logPaneHeight") private var logPaneHeight = 200.0

    private var isLogPaneVisible: Bool {
        model.isLogVisible && model.logPlacement == .pane
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, isInspectorVisible: $isInspectorVisible)
            Divider()
            HSplitView {
                GeometryReader { column in
                    // The grid always keeps room for its header and a few rows.
                    let tallest = max(LogPaneResizer.shortest, column.size.height - 190)
                    VStack(spacing: 0) {
                        FileTable(model: model)
                            .focused($isFileListFocused)
                        if isLogPaneVisible {
                            VStack(spacing: 0) {
                                LogPaneResizer(height: $logPaneHeight, tallest: tallest)
                                LogView(model: model, placement: .pane)
                                    .frame(height: min(max(logPaneHeight, LogPaneResizer.shortest), tallest))
                            }
                            .transition(.move(edge: .bottom))
                        }
                        Divider()
                        StatusBar(model: model)
                    }
                    // The log pane slides up from behind the bottom bar.
                    .clipped()
                    .animation(.easeInOut(duration: 0.2), value: isLogPaneVisible)
                }
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)

                if isInspectorVisible {
                    InspectorPane(model: model)
                        .frame(minWidth: 300, idealWidth: 350, maxWidth: 560, maxHeight: .infinity)
                }
            }
            // Lists every file that choosing the trailer removes, before anything is touched.
            .alert(
                model.trailerRequest?.title ?? "",
                isPresented: Binding(get: { model.trailerRequest != nil }, set: { if !$0 { model.trailerRequest = nil } }),
                presenting: model.trailerRequest
            ) { request in
                Button("Select trailer", role: .destructive) {
                    model.selectTrailer(request)
                }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                Text(request.message)
            }
        }
        // Start in the file list rather than a path field, so arrow keys and shortcuts work right away.
        .defaultFocus($isFileListFocused, true)
        .overlay {
            // While the preview is open the list is shown there instead.
            if model.isShowingShortcuts && !model.preview.isOpen {
                ShortcutsOverlay { model.isShowingShortcuts = false }
            }
        }
        .onAppear { model.installKeyboardShortcuts() }
        .sheet(item: $model.archiveRequest) { request in
            ArchiveSheet(movies: request.movies, libraries: model.archiveLibraries) { library in
                model.archive(request.movies, to: library)
            }
        }
        .sheet(item: $model.libraryDraft) { draft in
            AddLibrarySheet(folder: draft.folder) { name in
                model.addArchiveLibrary(name: name, folder: draft.folder)
            }
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
            presenting: model.alert
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
    }
}

/// The top edge of the docked log: a divider that can be dragged up and down to resize the pane.
struct LogPaneResizer: View {
    static let shortest = 80.0

    @Binding var height: Double
    /// As tall as the pane may get in the window as it is now.
    let tallest: Double

    @LocalState private var heightAtDragStart: Double?
    @LocalState private var isHovering = false

    var body: some View {
        // A strip taller than its hairline, to take hold of.
        Divider()
            .frame(maxWidth: .infinity)
            .frame(height: 7)
            .background(.bar)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard hovering != isHovering else { return }
                isHovering = hovering
                if hovering { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                // Measured in the window, as the strip itself moves with the drag.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = heightAtDragStart ?? min(max(height, Self.shortest), tallest)
                        heightAtDragStart = start
                        height = Self.height(from: start, draggedBy: drag.translation.height, tallest: tallest)
                    }
                    .onEnded { _ in heightAtDragStart = nil }
            )
            .help("Drag to resize the log")
    }

    /// Dragging up makes the pane taller, within what the window allows.
    static func height(from start: Double, draggedBy translation: Double, tallest: Double) -> Double {
        min(max(start - translation, shortest), max(tallest, shortest))
    }
}

struct StatusBar: View {
    let model: AppModel

    var body: some View {
        let activities = model.activities
        HStack(spacing: 10) {
            Text(summary)
                .fixedSize()
            if model.selection.count > 1 {
                Divider().frame(height: 12)
                Text(selectionSummary)
                    .fixedSize()
            }
            Spacer(minLength: 16)
            if !activities.isEmpty {
                Text(activities.map(\.summary).joined(separator: "  ·  "))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(activities.map(\.summary).joined(separator: "\n"))
                progressBar(for: activities)
                    .frame(width: 140)
            }
            Button {
                model.toggleLog()
            } label: {
                Label("View logs", systemImage: "list.bullet.rectangle")
                    .foregroundStyle(model.isLogVisible ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .help(model.isLogVisible ? "Hide the log (L)" : "Show the log of what has been done in this session (L)")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(.bar)
    }

    /// One bar for everything in progress: the average when every task can report how far along it
    /// is, otherwise an indeterminate bar.
    @ViewBuilder private func progressBar(for activities: [Activity]) -> some View {
        let fractions = activities.compactMap(\.fraction)
        if fractions.count == activities.count {
            ProgressView(value: fractions.reduce(0, +) / Double(fractions.count))
                .progressViewStyle(.linear)
        } else {
            ProgressView()
                .progressViewStyle(.linear)
        }
    }

    private var selectionSummary: String {
        let selected = model.selectedFiles
        let size = ByteCountFormatter.string(fromByteCount: selected.reduce(0) { $0 + $1.fileSize }, countStyle: .file)
        return "\(selected.count) selected · \(size)"
    }

    private var summary: String {
        let shown = model.visibleFiles.count
        let total = model.files.count
        let size = ByteCountFormatter.string(
            fromByteCount: model.visibleFiles.reduce(0) { $0 + $1.fileSize }, countStyle: .file
        )
        let count = shown == total ? "\(total) \(total == 1 ? "file" : "files")" : "\(shown) of \(total) files"
        // "Has trailers" is set out of sight in a menu, so the list says when it is narrowed by it.
        let scope = model.showsOnlyMoviesWithTrailers ? " · movies with trailers only" : ""
        return total == 0 ? "No files" : "\(count) · \(size)\(scope)"
    }
}
