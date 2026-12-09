import AppKit
import SwiftUI

/// The menu under the "MKV folder" button. It is built by hand because a SwiftUI menu can only show
/// an option as a checkmark, and this one is shown as a switch.
@MainActor
enum FolderOptionsMenu {
    static func make(for model: AppModel) -> NSMenu {
        let menu = NSMenu()
        func add(_ view: SwitchMenuItemView) {
            let item = NSMenuItem()
            item.view = view
            menu.addItem(item)
        }
        add(SwitchMenuItemView(
            title: "Include subfolders", isOn: model.isRecursive,
            toolTip: "Find MKV files in all subfolders of the MKV folder"
        ) { [weak model] isOn in
            model?.isRecursive = isOn
        })
        add(SwitchMenuItemView(
            title: "Has trailers", isOn: model.showsOnlyMoviesWithTrailers,
            toolTip: "List only the movies that have a trailer or trailer candidates"
        ) { [weak model] isOn in
            model?.showsOnlyMoviesWithTrailers = isOn
        })
        return menu
    }

}

/// The menu under the "Archive libraries" button: the libraries, each with what can be done to it,
/// and a way to add one.
@MainActor
enum ArchiveLibrariesMenu {
    static func make(for model: AppModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for library in model.archiveLibraries {
            let item = NSMenuItem(title: library.name, action: nil, keyEquivalent: "")
            if #available(macOS 14.4, *) { item.subtitle = library.path }
            item.toolTip = library.path
            let actions = NSMenu()
            actions.addItem(ActionMenuItem(title: "Show in Finder") { [weak model] in model?.revealFolder(library.url) })
            actions.addItem(ActionMenuItem(title: "Remove from list") { [weak model] in model?.removeArchiveLibrary(library) })
            item.submenu = actions
            menu.addItem(item)
        }
        if model.archiveLibraries.isEmpty {
            let none = NSMenuItem(title: "No libraries yet", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(title: "Add library…") { [weak model] in model?.chooseArchiveLibraryFolder() })
        return menu
    }
}

extension NSMenu {
    /// Opens the menu just below `anchor`, their left edges in line.
    @MainActor func popUp(below anchor: NSView) {
        let gap: CGFloat = 4
        let corner = NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY + gap : -gap)
        popUp(positioning: nil, at: corner, in: anchor)
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run() {
        handler()
    }
}

/// A menu item with a switch in front of its title. A click anywhere on it flips the switch, and the
/// menu stays open to show the new state.
final class SwitchMenuItemView: NSView {
    private let toggle = NSSwitch()
    private let onChange: (Bool) -> Void

    var isOn: Bool { toggle.state == .on }

    init(title: String, isOn: Bool, toolTip: String, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.target = self
        toggle.action = #selector(switched)
        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)

        let row = NSStackView(views: [toggle, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 5, left: 12, bottom: 5, right: 16)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        frame.size = row.fittingSize
        // Stretched to the menu's width, so the whole row takes the click whichever item is the widest.
        autoresizingMask = [.width]
        self.toolTip = toolTip
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func switched() {
        onChange(isOn)
    }

    // A click on the title or the space around it counts as a click on the switch.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        toggle.state = isOn ? .off : .on
        switched()
    }
}

/// Gives a SwiftUI button the AppKit view its menu is positioned against.
struct MenuAnchor: NSViewRepresentable {
    final class Holder {
        weak var view: NSView?
    }

    let holder: Holder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        holder.view = view
    }
}
