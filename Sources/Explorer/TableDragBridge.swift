import AppKit
import ObjectiveC
import SwiftUI

/// Makes rows dragged out of a SwiftUI `Table` behave like files dragged out of Finder.
///
/// SwiftUI hands dragged rows to the pasteboard lazily: the file location is only filled in
/// on request, and apps that read it straight away (InDesign and many other pro apps) get an
/// empty value, so the drop does nothing. It also only offers "copy" to other apps. This swaps
/// in a plain file URL per row, written up front, and offers copy, move, link and generic
/// outside the app, like Finder. Tables without this background keep SwiftUI's behaviour.
struct TableDragBridge: NSViewRepresentable {
    /// The file behind each row, in the order the table shows them.
    let urls: () -> [URL]

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.urls = urls
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.urls = urls
    }

    final class ProbeView: NSView {
        var urls: () -> [URL] = { [] }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            // Every drag starts with a mouse-down on a row: hook the table up just before.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                      let table = Self.tableView(at: event.locationInWindow, in: window) else { return event }
                let row = table.row(at: table.convert(event.locationInWindow, from: nil))
                RowDragHooks.attach(table, pressedRow: row) { [weak self] row in
                    guard let urls = self?.urls(), urls.indices.contains(row) else { return nil }
                    return urls[row]
                }
                return event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private static func tableView(at point: NSPoint, in window: NSWindow) -> NSTableView? {
            var view = window.contentView?.hitTest(point)
            while let v = view {
                if let table = v as? NSTableView { return table }
                view = v.superview
            }
            return nil
        }
    }
}

/// The runtime hooks behind `TableDragBridge`, in two layers, both through public AppKit
/// selectors and only for tables that were attached:
/// 1. the data source's pasteboard writer returns the row's file URL (how SwiftUI's table works today);
/// 2. as a safety net, when the table begins a drag, any dragged item that isn't a file URL yet is
///    swapped for one. Every AppKit drag starts there, so this holds even if SwiftUI changes how it
///    writes rows (SwiftUI's own item providers never give other apps a file URL).
/// `scripts/check-drag.sh` checks both layers.
enum RowDragHooks {
    /// Test switch: EXPLORER_DRAG_HOOK=off (no hooks), =session (only the safety net).
    static let mode = ProcessInfo.processInfo.environment["EXPLORER_DRAG_HOOK"] ?? "all"

    private final class Lookup {
        let url: (Int) -> URL?
        let pressedRow: Int
        init(_ url: @escaping (Int) -> URL?, pressedRow: Int) { self.url = url; self.pressedRow = pressedRow }
    }

    private static var lookupKey = 0
    private static var hooked = Set<String>()
    private static var warned = false

    static func attach(_ table: NSTableView, pressedRow: Int, url: @escaping (Int) -> URL?) {
        guard mode != "off" else { return }
        objc_setAssociatedObject(table, &lookupKey, Lookup(url, pressedRow: pressedRow), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if mode == "all", let source = table.dataSource {
            let cls: AnyClass = type(of: source)
            hookOutlineWriter(cls)
            hookTableWriter(cls)
        }
        hookBeginSession(type(of: table))
        hookOperationMask(type(of: table))
        if mode == "all" && !writerHooked(table) && !warned {
            warned = true
            NSLog("Explorer: the details list's pasteboard writer can't be hooked (SwiftUI changed?); the drag-start safety net supplies the file URLs")
        }
    }

    private static func lookup(_ table: NSTableView) -> Lookup? {
        objc_getAssociatedObject(table, &lookupKey) as? Lookup
    }

    /// Which layers are in place for this table (for scripts/check-drag.sh).
    static func status(_ table: NSTableView) -> String {
        "writer=\(writerHooked(table)) session=\(hooked.contains(NSStringFromClass(type(of: table)) + " " + NSStringFromSelector(beginSession)))"
    }

    private static func writerHooked(_ table: NSTableView) -> Bool {
        guard lookup(table) != nil, let source = table.dataSource else { return false }
        let name = NSStringFromClass(type(of: source))
        return hooked.contains(name + " " + NSStringFromSelector(outlineWriter))
            || hooked.contains(name + " " + NSStringFromSelector(tableWriter))
    }

    /// The file URLs Finder would put on the pasteboard, offered for the rows being dragged.
    static func writer(for table: NSTableView, row: Int) -> NSPasteboardWriting? {
        guard row >= 0, let url = lookup(table)?.url(row) else { return nil }
        return url as NSURL
    }

    /// Operations offered for an attached table (nil: keep the table's own). Other apps get what
    /// Finder offers; inside Explorer the drop target picks move or copy (another disk, Option),
    /// which SwiftUI's own mask (move only) would refuse in the icon views of another window.
    static func mask(for table: NSTableView, context: NSDraggingContext) -> NSDragOperation? {
        guard lookup(table) != nil else { return nil }
        return context == .outsideApplication ? [.copy, .move, .link, .generic] : [.copy, .move, .generic]
    }

    /// The safety net: dragged items that aren't file URLs become file URLs, keeping their images.
    /// The rows are the ones a table drags: the selection if the press was on a selected row,
    /// else the pressed row. If the count doesn't match, the items are left alone.
    static func fileItems(for table: NSTableView, _ items: [NSDraggingItem]) -> [NSDraggingItem] {
        guard let lookup = lookup(table) else { return items }
        if items.allSatisfy({ ($0.item as? NSURL)?.isFileURL == true }) { return items }
        let pressed = lookup.pressedRow
        let rows = table.selectedRowIndexes.contains(pressed) ? Array(table.selectedRowIndexes) : [pressed]
        let urls = rows.compactMap { lookup.url($0) }
        guard urls.count == items.count else {
            NSLog("Explorer: dragged \(items.count) rows but found \(urls.count) files; drag left as is")
            return items
        }
        return zip(urls, items).map { url, old in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.draggingFrame = old.draggingFrame
            item.imageComponentsProvider = old.imageComponentsProvider
            return item
        }
    }

    private static let outlineWriter = #selector(NSOutlineViewDataSource.outlineView(_:pasteboardWriterForItem:))
    private static let tableWriter = #selector(NSTableViewDataSource.tableView(_:pasteboardWriterForRow:))
    private static let beginSession = #selector(NSView.beginDraggingSession(with:event:source:))

    // SwiftUI's Table is (today) an outline view whose data source writes `ItemProviderWrapper`s.
    private static func hookOutlineWriter(_ cls: AnyClass) {
        let selector = outlineWriter
        typealias Original = @convention(c) (AnyObject, Selector, NSOutlineView, AnyObject) -> NSPasteboardWriting?
        replace(selector, in: cls, as: Original.self) { original in
            let block: @convention(block) (AnyObject, NSOutlineView, AnyObject) -> NSPasteboardWriting? = { this, outline, item in
                writer(for: outline, row: outline.row(forItem: item)) ?? original(this, selector, outline, item)
            }
            return imp_implementationWithBlock(block)
        }
    }

    // In case a future SwiftUI uses a plain table view.
    private static func hookTableWriter(_ cls: AnyClass) {
        let selector = tableWriter
        typealias Original = @convention(c) (AnyObject, Selector, NSTableView, Int) -> NSPasteboardWriting?
        replace(selector, in: cls, as: Original.self) { original in
            let block: @convention(block) (AnyObject, NSTableView, Int) -> NSPasteboardWriting? = { this, table, row in
                writer(for: table, row: row) ?? original(this, selector, table, row)
            }
            return imp_implementationWithBlock(block)
        }
    }

    private static func hookBeginSession(_ cls: AnyClass) {
        let selector = beginSession
        typealias Original = @convention(c) (AnyObject, Selector, NSArray, NSEvent, AnyObject) -> NSDraggingSession
        replace(selector, in: cls, as: Original.self) { original in
            let block: @convention(block) (AnyObject, NSArray, NSEvent, AnyObject) -> NSDraggingSession = { this, items, event, source in
                var list = items as? [NSDraggingItem] ?? []
                if let table = this as? NSTableView { list = fileItems(for: table, list) }
                return original(this, selector, list as NSArray, event, source)
            }
            return imp_implementationWithBlock(block)
        }
    }

    private static func hookOperationMask(_ cls: AnyClass) {
        let selector = #selector(NSDraggingSource.draggingSession(_:sourceOperationMaskFor:))
        typealias Original = @convention(c) (AnyObject, Selector, NSDraggingSession, Int) -> UInt
        replace(selector, in: cls, as: Original.self) { original in
            let block: @convention(block) (AnyObject, NSDraggingSession, Int) -> UInt = { this, session, context in
                if let table = this as? NSTableView, let ctx = NSDraggingContext(rawValue: context),
                   let mask = RowDragHooks.mask(for: table, context: ctx) {
                    return mask.rawValue
                }
                return original(this, selector, session, context)
            }
            return imp_implementationWithBlock(block)
        }
    }

    /// Swaps in a new implementation on `cls` itself (not on a superclass), once per class.
    private static func replace<F>(_ selector: Selector, in cls: AnyClass, as _: F.Type,
                                   make: (F) -> IMP) {
        let id = NSStringFromClass(cls) + " " + NSStringFromSelector(selector)
        guard !hooked.contains(id) else { return }
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: F.self)
        let imp = make(original)
        if !class_addMethod(cls, selector, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
        hooked.insert(id)
    }
}

