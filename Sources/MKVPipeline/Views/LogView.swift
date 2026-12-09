import AppKit
import SwiftUI

/// The session's log: one line per operation, each with the time it happened. It is shown either
/// as a pane in the main window or in a window of its own; a button here switches between the two.
struct LogView: View {
    let model: AppModel
    /// Where this copy of the view is being shown.
    let placement: LogPlacement

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.logEntries.isEmpty {
                Text("Nothing has been done yet in this session.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                entries
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Log")
                .font(.headline)
            CountBadge(count: model.logEntries.count)
            Spacer()
            Button {
                model.logPlacement = placement == .pane ? .window : .pane
            } label: {
                Image(systemName: placement == .pane ? "macwindow.on.rectangle" : "rectangle.bottomthird.inset.filled")
            }
            .help(placement == .pane ? "Show the log in a window of its own" : "Show the log as a pane in the main window")
            Button {
                model.isLogVisible = false
            } label: {
                Image(systemName: "xmark")
            }
            .help("Hide the log (L)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var entries: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.logEntries) { entry in
                        LogRow(entry: entry)
                            .id(entry.id)
                    }
                }
                .padding(.vertical, 4)
            }
            // The newest line is kept in view.
            .onChange(of: model.logEntries.count) {
                if let last = model.logEntries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onAppear {
                if let last = model.logEntries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}

private struct LogRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.date.formatted(date: .omitted, time: .standard))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 86, alignment: .leading)
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 16)
            Text(entry.message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }

    private var symbol: String {
        switch entry.kind {
        case .info: "circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch entry.kind {
        case .info: Color.secondary.opacity(0.4)
        case .success: .green
        case .warning: .yellow
        case .error: .red
        }
    }
}

/// Owns the log's own window, for when the log is not shown as a pane.
@MainActor
final class LogWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private weak var model: AppModel?

    func setShown(_ shown: Bool, model: AppModel) {
        guard shown else {
            window?.orderOut(nil)
            return
        }
        self.model = model
        let window = self.window ?? makeWindow(model: model)
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(model: AppModel) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.title = "Log"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 380, height: 160)
        window.contentView = NSHostingView(rootView: LogView(model: model, placement: .window))
        window.center()
        window.setFrameAutosaveName("LogWindow")
        window.delegate = self
        return window
    }

    /// Closing the window hides the log, the same as its own button does.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model?.isLogVisible = false
        return false
    }
}
