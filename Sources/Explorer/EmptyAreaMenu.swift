import AppKit
import ExplorerCore
import SwiftUI

/// Right-click (or Ctrl-click) on the empty part of the details list opens the folder menu,
/// like Explorer. SwiftUI's table only offers menus on rows, so this watches for clicks
/// inside the table that don't land on a row.
struct EmptyAreaMenu: NSViewRepresentable {
    let state: BrowserState

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.state = state
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.state = state
    }

    final class ProbeView: NSView {
        weak var state: BrowserState?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, let state = self.state, let window = self.window, event.window === window else { return event }
                if event.type == .leftMouseDown && !event.modifierFlags.contains(.control) { return event }
                guard self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                      let table = Self.tableView(at: event.locationInWindow, in: window),
                      table.row(at: table.convert(event.locationInWindow, from: nil)) == -1 else { return event }
                state.selection = []
                NSMenu.popUpContextMenu(FolderBackgroundMenu.make(for: state), with: event, for: table)
                return nil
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

/// The same choices as the SwiftUI background menu, built in AppKit.
enum FolderBackgroundMenu {
    static func make(for state: BrowserState) -> NSMenu {
        let menu = NSMenu()

        let view = NSMenu()
        for mode in ViewMode.allCases {
            view.addItem(item(mode.title, checked: state.viewMode == mode) { state.setViewMode(mode) })
        }
        menu.addItem(submenu("View", view))

        let sort = NSMenu()
        for field in SortField.allCases where field != .folder || state.isSearchActive {
            sort.addItem(item(field.title, checked: state.sortField == field) { state.setSort(field, ascending: state.sortAscending) })
        }
        sort.addItem(.separator())
        sort.addItem(item("Ascending", checked: state.sortAscending) { state.setSort(state.sortField, ascending: true) })
        sort.addItem(item("Descending", checked: !state.sortAscending) { state.setSort(state.sortField, ascending: false) })
        menu.addItem(submenu("Sort by", sort))

        menu.addItem(item("Show hidden items", checked: state.showHidden) { state.setShowHidden(!state.showHidden) })
        menu.addItem(item("Refresh") { state.reload() })
        menu.addItem(.separator())

        let canPaste = NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        menu.addItem(item("Paste", enabled: canPaste) { state.paste() })
        if let title = UndoCenter.shared.undoTitle { menu.addItem(item("Undo \(title)") { state.undo() }) }
        if let title = UndoCenter.shared.redoTitle { menu.addItem(item("Redo \(title)") { state.redo() }) }
        menu.addItem(.separator())

        menu.addItem(item("New folder", key: "n", modifiers: [.command, .shift]) { state.newFolder() })
        menu.addItem(item("New text document") { state.newTextFile() })
        menu.addItem(.separator())

        let folder = state.current
        if QuickAccess.shared.isPinned(folder) {
            menu.addItem(item("Unpin from Quick access") { QuickAccess.shared.unpin(folder) })
        } else {
            menu.addItem(item("Pin to Quick access") { QuickAccess.shared.pin(folder) })
        }
        menu.addItem(item("Open in Terminal") { SystemActions.openInTerminal(folder) })
        menu.addItem(item("Copy path") { SystemActions.copyPaths([folder]) })
        menu.addItem(.separator())
        menu.addItem(item("Properties") { state.showProperties([folder]) })
        return menu
    }

    private static func item(_ title: String, checked: Bool = false, enabled: Bool = true, key: String = "",
                             modifiers: NSEvent.ModifierFlags = [], _ action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, key: key, action: action)
        item.keyEquivalentModifierMask = modifiers
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        return item
    }

    private static func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, key: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}
