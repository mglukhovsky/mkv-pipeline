import AppKit
import SwiftUI

/// Makes rows dragged out of the grid show their filename instead of a picture of the whole row.
///
/// SwiftUI's `Table` has no way to set this, so the hook goes on the AppKit outline view underneath:
/// its data source is wrapped by one that passes every call through and only adjusts the drag pictures.
/// If the outline view cannot be found, dragging still works and shows the row as before.
struct FilenameDragImage: NSViewRepresentable {
    /// Changes when the grid's contents do, so the hook is re-checked after SwiftUI rebuilds the table.
    let rowCount: Int

    func makeNSView(context: Context) -> InstallerView {
        InstallerView()
    }

    func updateNSView(_ view: InstallerView, context: Context) {
        view.installSoon()
    }

    final class InstallerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installSoon()
        }

        /// Deferred: the table's own views may not exist yet while SwiftUI is still laying out.
        func installSoon() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let outline = self.nearestOutlineView() else { return }
                DragImageDataSource.install(on: outline)
            }
        }

        /// The outline view sharing the closest ancestor with this view, i.e. the grid this sits behind.
        private func nearestOutlineView() -> NSOutlineView? {
            func search(_ view: NSView) -> NSOutlineView? {
                if let outline = view as? NSOutlineView { return outline }
                for subview in view.subviews {
                    if let match = search(subview) { return match }
                }
                return nil
            }
            var ancestor = superview
            while let current = ancestor {
                if let match = search(current) { return match }
                ancestor = current.superview
            }
            return nil
        }
    }
}

/// Stands in front of the table's real data source, forwarding everything to it.
final class DragImageDataSource: NSObject, NSOutlineViewDataSource {
    nonisolated(unsafe) private static var associationKey: UInt8 = 0
    /// SwiftUI's data source. Read from `responds(to:)`, which AppKit may call off the main actor's checks.
    nonisolated(unsafe) private weak var original: NSObject?

    @MainActor static func install(on outline: NSOutlineView) {
        guard let current = outline.dataSource as? NSObject, !(current is DragImageDataSource) else { return }
        let proxy = (objc_getAssociatedObject(outline, &associationKey) as? DragImageDataSource) ?? DragImageDataSource()
        proxy.original = current
        // Kept alive by the outline view, whose own reference to its data source is weak.
        objc_setAssociatedObject(outline, &associationKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        outline.dataSource = proxy
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }

    func outlineView(
        _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]
    ) {
        (original as? NSOutlineViewDataSource)?.outlineView?(
            outlineView, draggingSession: session, willBeginAt: screenPoint, forItems: draggedItems
        )
        guard let window = outlineView.window else { return }
        let pointer = outlineView.convert(window.convertPoint(fromScreen: screenPoint), from: nil)

        // Each dragged row carries its file's URL; its picture becomes that file's name, kept on its own line.
        session.enumerateDraggingItems(
            options: [], for: outlineView, classes: [NSURL.self], searchOptions: [.urlReadingFileURLsOnly: true]
        ) { item, _, _ in
            guard let url = item.item as? URL else { return }
            let image = Self.image(forFilename: url.lastPathComponent)
            let frame = NSRect(
                x: pointer.x - 14, y: item.draggingFrame.midY - image.size.height / 2,
                width: image.size.width, height: image.size.height
            )
            item.setDraggingFrame(frame, contents: image)
        }
    }

    /// The filename on a rounded accent-coloured label, as Finder shows a dragged item's name.
    static func image(forFilename filename: String) -> NSImage {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let text = NSAttributedString(string: filename, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ])
        let padding = NSSize(width: 8, height: 3)
        let textSize = NSSize(width: min(ceil(text.size().width), 360), height: ceil(text.size().height))
        let size = NSSize(width: textSize.width + 2 * padding.width, height: textSize.height + 2 * padding.height)
        return NSImage(size: size, flipped: false) { bounds in
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
            text.draw(in: bounds.insetBy(dx: padding.width, dy: padding.height))
            return true
        }
    }
}
