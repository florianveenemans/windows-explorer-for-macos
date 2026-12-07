import ExplorerCore
import SwiftUI

@main
struct ExplorerApp: App {
    var body: some Scene {
        // Each window remembers its tabs, so windows come back where you left them.
        WindowGroup("Explorer", for: WindowSpec.self) { $spec in
            BrowserWindow(spec: $spec)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 740)
        .commands {
            SidebarCommands()
        }

        Window("File operations", id: OperationCenter.windowID) {
            OperationsView()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
    }
}

/// What a window restores: its tabs' folders and which tab is active.
struct WindowSpec: Codable, Hashable {
    var tabs: [String]
    var active: Int

    static let homeToken = "home:"
    static func folder(_ url: URL) -> WindowSpec { WindowSpec(tabs: [url.path], active: 0) }
}

/// The tabs of one window, plus window-wide settings such as the preview pane.
@Observable
final class WindowModel {
    private(set) var tabs: [BrowserState]
    private(set) var activeIndex: Int
    private(set) var showPreview = Prefs.defaults.bool(forKey: "showPreview")

    var active: BrowserState { tabs[activeIndex] }
    var spec: WindowSpec {
        WindowSpec(tabs: tabs.map { $0.isHomePage ? WindowSpec.homeToken : $0.current.path }, active: activeIndex)
    }

    init(spec: WindowSpec?) {
        // New windows open on Home, like Explorer.
        let paths = spec?.tabs.isEmpty == false ? spec!.tabs : [WindowSpec.homeToken]
        tabs = paths.map { path in
            path == WindowSpec.homeToken
                ? BrowserState(start: BrowserState.homeFolder, homePage: true)
                : BrowserState(start: URL(fileURLWithPath: path))
        }
        activeIndex = min(max(spec?.active ?? 0, 0), paths.count - 1)
    }

    func start() {
        tabs.forEach { $0.start() }
    }

    func newTab(_ url: URL? = nil, activate: Bool = true) {
        let tab = url.map { BrowserState(start: $0) } ?? BrowserState(start: BrowserState.homeFolder, homePage: true)
        tab.start()
        tabs.insert(tab, at: activeIndex + 1)
        if activate { activeIndex += 1 }
    }

    /// Returns true when that was the last tab, so the window should close.
    func close(_ index: Int) -> Bool {
        guard tabs.count > 1 else { return true }
        tabs.remove(at: index)
        if activeIndex > index || activeIndex >= tabs.count { activeIndex = max(activeIndex - 1, 0) }
        return false
    }

    func select(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        activeIndex = index
        active.listFocusRequest += 1
    }

    func selectNext() { select((activeIndex + 1) % tabs.count) }
    func selectPrevious() { select((activeIndex - 1 + tabs.count) % tabs.count) }

    /// Drag a tab onto another tab to reorder.
    func moveTab(_ id: UUID, to target: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }), from != target, tabs.indices.contains(target) else { return }
        let activeID = active.id
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: target)
        activeIndex = tabs.firstIndex { $0.id == activeID } ?? 0
    }

    func setShowPreview(_ on: Bool) {
        showPreview = on
        Prefs.defaults.set(on, forKey: "showPreview")
    }

    var showPreviewBinding: Binding<Bool> {
        Binding(get: { self.showPreview }, set: { self.setShowPreview($0) })
    }

    /// Window-level shortcuts first (tabs, preview pane), then the active tab's.
    func handleKey(_ event: NSEvent, window: NSWindow?, newWindow: () -> Void) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let cmd = mods.contains(.command) || mods.contains(.control)
        let shift = mods.contains(.shift)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if cmd && !shift && key == "t" { newTab(); return true }
        if cmd && !shift && key == "w" {
            if close(activeIndex) { window?.performClose(nil) }
            return true
        }
        if mods.contains(.control) && event.keyCode == 48 { // Ctrl+Tab / Ctrl+Shift+Tab
            if shift { selectPrevious() } else { selectNext() }
            return true
        }
        if mods.contains(.command) && shift && (event.keyCode == 30 || event.keyCode == 33) { // ⌘⇧] / ⌘⇧[
            if event.keyCode == 30 { selectNext() } else { selectPrevious() }
            return true
        }
        let digits: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]
        if cmd && !shift, let n = digits[event.keyCode] { // ⌘1…⌘8 select a tab, ⌘9 the last one
            select(n == 9 ? tabs.count - 1 : n - 1)
            return true
        }
        if mods == .option && key == "p" { // Alt+P: preview pane
            setShowPreview(!showPreview)
            return true
        }
        return active.handleKey(event, newWindow: newWindow)
    }
}

/// Undo history shared by every window, like Explorer's.
@Observable
final class UndoCenter {
    static let shared = UndoCenter()
    @ObservationIgnored private let history = UndoHistory()
    private(set) var undoTitle: String?
    private(set) var redoTitle: String?

    func record(_ title: String, _ steps: [UndoStep]) {
        history.record(UndoGroup(title: title, steps: steps))
        sync()
    }

    func undo() -> (group: UndoGroup, restored: [URL])? { run("undo") { try history.undo() } }
    func redo() -> (group: UndoGroup, restored: [URL])? { run("redo") { try history.redo() } }

    private func run(_ verb: String, _ action: () throws -> (group: UndoGroup, restored: [URL])?) -> (group: UndoGroup, restored: [URL])? {
        defer {
            sync()
            NotificationCenter.default.post(name: .explorerFilesChanged, object: nil)
        }
        do {
            return try action()
        } catch {
            Alerts.error("Can't \(verb)", error.localizedDescription)
            return nil
        }
    }

    private func sync() {
        undoTitle = history.undoStack.last?.title
        redoTitle = history.redoStack.last?.title
    }
}

struct BrowserWindow: View {
    @Binding var spec: WindowSpec?
    @State private var model: WindowModel
    @State private var columns = NavigationSplitViewVisibility.all
    @Environment(\.openWindow) private var openWindow

    init(spec: Binding<WindowSpec?>) {
        _spec = spec
        _model = State(initialValue: WindowModel(spec: spec.wrappedValue))
    }

    var body: some View {
        let state = model.active
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(state: state)
                .navigationSplitViewColumnWidth(min: 170, ideal: 230, max: 380)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                TabStrip(model: model, leadingInset: columns == .detailOnly ? 76 : 8)
                VStack(spacing: 0) {
                    NavBar(state: state)
                    CommandBar(state: state, model: model)
                    Divider()
                    HSplitView {
                        Group {
                            if state.isHomePage {
                                HomeView(state: state)
                            } else if state.viewMode == .details {
                                FileTable(state: state)
                            } else {
                                IconGrid(state: state)
                            }
                        }
                        .frame(minWidth: 320, idealWidth: 900, maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                        if model.showPreview {
                            PreviewPane(state: state)
                                .frame(minWidth: 220, idealWidth: 300, maxWidth: 520, maxHeight: .infinity)
                        }
                    }
                    Divider()
                    StatusBar(state: state)
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .id(state.id) // each tab gets fresh view state (focus, scroll position)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .environment(model)
        .navigationTitle(state.isHomePage ? "Home" : FileManager.default.displayName(atPath: state.current.path))
        .background(KeyMonitor { event, window in
            model.handleKey(event, window: window, newWindow: { openWindow(value: WindowSpec.folder(model.active.current)) })
        })
        .sheet(item: Binding(get: { model.active.properties }, set: { model.active.properties = $0 })) { request in
            PropertiesView(urls: request.urls)
        }
        .onAppear {
            OperationCenter.shared.openWindow = openWindow
            model.start()
            if DebugDriver.model == nil {
                DebugDriver.model = model
                DebugDriver.startIfRequested()
            }
        }
        .onChange(of: model.spec) { _, newSpec in spec = newSpec }
    }
}
