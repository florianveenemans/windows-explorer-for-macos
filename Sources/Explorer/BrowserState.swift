import AppKit
import ExplorerCore
import SwiftUI
import UniformTypeIdentifiers

struct PropertiesRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
}

enum ViewMode: String, CaseIterable, Identifiable {
    case largeIcons, mediumIcons, details
    var id: String { rawValue }

    var title: String {
        switch self {
        case .largeIcons: return "Large icons"
        case .mediumIcons: return "Medium icons"
        case .details: return "Details"
        }
    }

    var symbol: String {
        switch self {
        case .largeIcons: return "square.grid.2x2"
        case .mediumIcons: return "square.grid.3x3"
        case .details: return "list.bullet"
        }
    }

    var iconSize: CGFloat { self == .largeIcons ? 112 : 56 }
}

enum SortField: String, CaseIterable, Identifiable {
    case name, modified, kind, size, folder
    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "Name"
        case .modified: return "Date modified"
        case .kind: return "Type"
        case .size: return "Size"
        case .folder: return "Folder"
        }
    }

    var keyPath: PartialKeyPath<FileEntry> {
        switch self {
        case .name: return \FileEntry.name
        case .modified: return \FileEntry.modified
        case .kind: return \FileEntry.kind
        case .size: return \FileEntry.sortSize
        case .folder: return \FileEntry.parentPath
        }
    }

    func comparator(_ order: SortOrder) -> KeyPathComparator<FileEntry> {
        switch self {
        case .name: return KeyPathComparator(\FileEntry.name, comparator: String.StandardComparator.localizedStandard, order: order)
        case .modified: return KeyPathComparator(\FileEntry.modified, order: order)
        case .kind: return KeyPathComparator(\FileEntry.kind, comparator: String.StandardComparator.localizedStandard, order: order)
        case .size: return KeyPathComparator(\FileEntry.sortSize, order: order)
        case .folder: return KeyPathComparator(\FileEntry.parentPath, comparator: String.StandardComparator.localizedStandard, order: order)
        }
    }
}

/// Where a tab is: a folder, or the Home page.
struct Location: Equatable {
    let url: URL
    let isHomePage: Bool
}

/// The view and sort remembered for each folder.
enum FolderViews {
    private static let key = "folderViews"
    private static let limit = 2000

    static func load(_ path: String) -> (mode: ViewMode, field: SortField, ascending: Bool)? {
        guard let raw = (Prefs.defaults.dictionary(forKey: key) as? [String: String])?[path] else { return nil }
        let parts = raw.split(separator: "|").map(String.init)
        guard parts.count == 3, let mode = ViewMode(rawValue: parts[0]), let field = SortField(rawValue: parts[1]) else { return nil }
        return (mode, field, parts[2] == "asc")
    }

    static func save(_ path: String, mode: ViewMode, field: SortField, ascending: Bool) {
        var all = (Prefs.defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[path] = "\(mode.rawValue)|\(field.rawValue)|\(ascending ? "asc" : "desc")"
        while all.count > limit, let any = all.keys.first(where: { $0 != path }) { all.removeValue(forKey: any) }
        Prefs.defaults.set(all, forKey: key)
    }

    /// Mostly pictures or videos → open in Large icons, like Explorer's Pictures folders.
    static func looksLikePictures(_ entries: [FileEntry]) -> Bool {
        let files = entries.filter { !$0.isFolder }
        guard files.count >= 4 else { return false }
        let media = files.filter { entry in
            guard let type = UTType(filenameExtension: entry.url.pathExtension) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .movie)
        }
        return Double(media.count) / Double(files.count) >= 0.6
    }
}

extension Notification.Name {
    /// Posted after undo/redo so every tab and window refreshes.
    static let explorerFilesChanged = Notification.Name("explorerFilesChanged")
}

/// Everything one tab shows: its folder, history, selection, search and pending edits.
@Observable
final class BrowserState: Identifiable {
    let id = UUID()
    static let searchLimit = 5000

    private(set) var current: URL
    private(set) var entries: [FileEntry] = []
    private(set) var backStack: [Location] = []
    private(set) var forwardStack: [Location] = []
    private(set) var showHidden = Prefs.defaults.bool(forKey: "showHidden")
    private(set) var viewMode = ViewMode.details
    /// Explorer's Home page (pinned folders + recent files) instead of a folder.
    private(set) var isHomePage = false
    /// Folder highlighted while something is dragged over it (icon views).
    var dropTarget: URL?

    var selection: Set<URL> = []
    var sortOrder: [KeyPathComparator<FileEntry>] = [SortField.name.comparator(.forward)]
    var columnCustomization = TableColumnCustomization<FileEntry>()
    private(set) var searchText = ""
    /// Results of a search through all subfolders; nil while not searching.
    private(set) var searchResults: [FileEntry]?
    private(set) var isSearching = false
    var renaming: URL?
    var isEditingAddress = false
    var properties: PropertiesRequest?
    var statusMessage: String?
    var listFocused = false
    var searchFocusRequest = 0
    var listFocusRequest = 0
    /// Icon views: how many icons fit in a row (for arrow keys) and where shift-select starts.
    var gridColumns = 1
    var selectionAnchor: URL?
    /// The fixed end of a Shift range (click or arrows); `selectionAnchor` is the end that moves.
    @ObservationIgnored private var rangeStart: URL?

    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var changeObserver: NSObjectProtocol?
    @ObservationIgnored private var started = false

    static let homeFolder = FileManager.default.homeDirectoryForCurrentUser.normalizedFileURL

    var location: Location { Location(url: current, isHomePage: isHomePage) }

    init(start: URL, homePage: Bool = false) {
        current = start.normalizedFileURL
        isHomePage = homePage
    }

    deinit {
        searchTask?.cancel()
        if let changeObserver { NotificationCenter.default.removeObserver(changeObserver) }
    }

    func start() {
        guard !started else { return }
        started = true
        changeObserver = NotificationCenter.default.addObserver(forName: .explorerFilesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
        if !go(location, select: [], record: false) {
            go(Location(url: Self.homeFolder, isHomePage: true), select: [], record: false)
        }
    }

    // MARK: What the list shows

    var isSearchActive: Bool { searchResults != nil }

    var visibleEntries: [FileEntry] {
        if isHomePage { return RecentFiles.shared.items.map(\.entry) } // most recent first
        var list = searchResults ?? entries
        list.sort(using: sortOrder)
        // Folders always on top, like Explorer.
        return list.filter(\.isFolder) + list.filter { !$0.isFolder }
    }

    var selectedURLs: [URL] { visibleEntries.filter { selection.contains($0.url) }.map(\.url) }

    var sortField: SortField {
        let keyPath = sortOrder.first?.keyPath
        return SortField.allCases.first { $0.keyPath == keyPath } ?? .name
    }

    var sortAscending: Bool { (sortOrder.first?.order ?? .forward) == .forward }

    func setSort(_ field: SortField, ascending: Bool) {
        sortOrder = [field.comparator(ascending ? .forward : .reverse)]
        rememberView()
    }

    /// For the details table: header clicks are remembered for this folder.
    var sortOrderBinding: Binding<[KeyPathComparator<FileEntry>]> {
        Binding(get: { self.sortOrder }, set: { self.sortOrder = $0; self.rememberView() })
    }

    var showHiddenBinding: Binding<Bool> {
        Binding(get: { self.showHidden }, set: { self.setShowHidden($0) })
    }

    func setShowHidden(_ on: Bool) {
        showHidden = on
        Prefs.defaults.set(on, forKey: "showHidden")
        reload()
        if isSearchActive { setSearch(searchText) }
    }

    var viewModeBinding: Binding<ViewMode> {
        Binding(get: { self.viewMode }, set: { self.setViewMode($0) })
    }

    func setViewMode(_ mode: ViewMode) {
        viewMode = mode
        rememberView()
        listFocusRequest += 1
    }

    // MARK: View per folder (like Explorer)

    private func rememberView() {
        guard !isHomePage else { return }
        FolderViews.save(current.path, mode: viewMode, field: sortField, ascending: sortAscending)
    }

    private func applyFolderView(_ url: URL, _ list: [FileEntry]) {
        if let saved = FolderViews.load(url.path) {
            viewMode = saved.mode
            sortOrder = [(saved.field == .folder ? .name : saved.field).comparator(saved.ascending ? .forward : .reverse)]
        } else {
            viewMode = FolderViews.looksLikePictures(list) ? .largeIcons : .details
            sortOrder = [SortField.name.comparator(.forward)]
        }
    }

    // MARK: Navigation

    func navigate(to url: URL, select: Set<URL> = []) {
        go(Location(url: url, isHomePage: false), select: select, record: true)
    }

    func showHome() {
        go(Location(url: Self.homeFolder, isHomePage: true), select: [], record: true)
    }

    @discardableResult
    private func go(_ target: Location, select: Set<URL>, record: Bool) -> Bool {
        let url = target.url.normalizedFileURL
        var list: [FileEntry] = []
        if !target.isHomePage {
            do {
                list = try FileOps.list(url, showHidden: showHidden)
            } catch {
                Alerts.error("Can't open “\(url.lastPathComponent)”", error.localizedDescription)
                return false
            }
        }
        let destination = Location(url: url, isHomePage: target.isHomePage)
        if record && destination != location {
            backStack.append(location)
            forwardStack.removeAll()
        }
        cancelSearch()
        current = url
        isHomePage = target.isHomePage
        entries = list
        dropTarget = nil
        if target.isHomePage {
            watcher = nil
            RecentFiles.shared.refresh()
        } else {
            applyFolderView(url, list)
        }
        selection = select
        selectionAnchor = select.first
        renaming = nil
        isEditingAddress = false
        if !target.isHomePage {
            watcher = DirectoryWatcher(url: url) { [weak self] in self?.reload() }
            QuickAccess.shared.visited(url)
        }
        listFocusRequest += 1
        return true
    }

    func goBack() {
        guard let previous = backStack.last else { return }
        let here = location
        backStack.removeLast() // a folder that's gone is dropped too, so the next Back gets past it
        if go(previous, select: [], record: false) { forwardStack.append(here) }
    }

    func goForward() {
        guard let next = forwardStack.last else { return }
        let here = location
        forwardStack.removeLast()
        if go(next, select: [], record: false) { backStack.append(here) }
    }

    var canGoUp: Bool { !isHomePage && current.path != "/" }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: current.deletingLastPathComponent(), select: [current])
    }

    /// Typed into the address bar: absolute, ~ or relative to the current folder.
    func go(toPath text: String) {
        var path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") { path = String(path.dropFirst().dropLast()) }
        guard !path.isEmpty else { return }
        if path.hasPrefix("~") { path = NSString(string: path).expandingTildeInPath }
        if !path.hasPrefix("/") { path = current.appendingPathComponent(path).path }
        let url = URL(fileURLWithPath: path).normalizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            Alerts.error("Can't find “\(text)”", "Check the spelling and try again.")
            return
        }
        open([url])
    }

    func reload() {
        if isHomePage {
            RecentFiles.shared.refresh()
            return
        }
        guard let list = try? FileOps.list(current, showHidden: showHidden) else {
            // The folder disappeared: fall back to the nearest folder that still exists.
            var parent = current.deletingLastPathComponent()
            while parent.path != "/" && !FileManager.default.fileExists(atPath: parent.path) {
                parent = parent.deletingLastPathComponent()
            }
            go(Location(url: parent, isHomePage: false), select: [], record: false)
            return
        }
        entries = list
        if isSearchActive { refreshSearchResults() }
        let existing = Set((searchResults ?? entries).map(\.url))
        selection = selection.intersection(existing)
        if let r = renaming, !existing.contains(r) { renaming = nil }
    }

    // MARK: Search (current folder instantly, then every subfolder)

    var searchBinding: Binding<String> {
        Binding(get: { self.searchText }, set: { self.setSearch($0) })
    }

    func setSearch(_ text: String) {
        // Searching from Home searches your home folder, so switch to it first.
        if isHomePage && !text.trimmingCharacters(in: .whitespaces).isEmpty { navigate(to: Self.homeFolder) }
        searchText = text
        searchTask?.cancel()
        searchTask = nil
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            searchResults = nil
            isSearching = false
            return
        }
        searchResults = entries.filter { FileOps.matches($0.name, query) }
        isSearching = true
        let root = current
        let hidden = showHidden
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300)) // wait until typing pauses
            guard !Task.isCancelled else { return }
            let stream = FileOps.search(in: root, query: query, showHidden: hidden, skipTopLevel: true,
                                        limit: Self.searchLimit)
            for await batch in stream {
                guard !Task.isCancelled, let self else { return }
                self.searchResults?.append(contentsOf: batch)
            }
            if !Task.isCancelled { self?.isSearching = false }
        }
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchText = ""
        searchResults = nil
        isSearching = false
    }

    /// After a change: drop results that are gone, re-read the rest, add new matches in this folder.
    private func refreshSearchResults() {
        guard let results = searchResults else { return }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        var fresh = results.compactMap { e in FileManager.default.fileExists(atPath: e.url.path) ? FileOps.entry(for: e.url) : nil }
        let known = Set(fresh.map(\.url))
        fresh += entries.filter { FileOps.matches($0.name, query) && !known.contains($0.url) }
        searchResults = fresh
    }

    // MARK: Opening

    func open(_ urls: [URL]) {
        let items = urls.map { FileOps.entry(for: $0) }
        for item in items where !item.isFolder { NSWorkspace.shared.open(item.url) }
        if let folder = items.first(where: \.isFolder) { navigate(to: folder.url) }
    }

    // MARK: Selection by mouse (icon views; the details table handles its own)

    /// A click on an item: ⌘ toggles, Shift selects a range, otherwise just this item.
    func select(_ url: URL, modifiers flags: NSEvent.ModifierFlags) {
        if flags.contains(.command) {
            if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
            selectionAnchor = url
            rangeStart = url
        } else if flags.contains(.shift), let anchor = rangeStartInSelection ?? selectionAnchor {
            let urls = visibleEntries.map(\.url)
            if let a = urls.firstIndex(of: anchor), let b = urls.firstIndex(of: url) {
                selection = Set(urls[min(a, b)...max(a, b)])
                rangeStart = anchor
            }
        } else {
            selection = [url]
            selectionAnchor = url
            rangeStart = url
        }
    }

    /// Arrow keys in the icon views.
    private func moveSelection(by delta: Int, extend: Bool) {
        let urls = visibleEntries.map(\.url)
        guard !urls.isEmpty else { return }
        // Start from the anchor if it's still selected, else from the first selected item.
        let anchor = selectionAnchor.flatMap { selection.contains($0) ? $0 : nil }
        let from = anchor.flatMap { urls.firstIndex(of: $0) } ?? urls.firstIndex { selection.contains($0) }
        let target = from.map { min(max($0 + delta, 0), urls.count - 1) } ?? 0
        // Shift: the range runs from the fixed end to the new spot, so moving back shrinks it.
        if extend, let start = rangeStartInSelection ?? anchor ?? urls.first(where: { selection.contains($0) }),
           let startIndex = urls.firstIndex(of: start) {
            selection = Set(urls[min(startIndex, target)...max(startIndex, target)])
            rangeStart = start
        } else {
            selection = [urls[target]]
            rangeStart = urls[target]
        }
        selectionAnchor = urls[target]
    }

    private var rangeStartInSelection: URL? {
        rangeStart.flatMap { selection.contains($0) ? $0 : nil }
    }

    // MARK: Clipboard

    func copy(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Clipboard.shared.put(urls, cut: false)
    }

    func cut(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Clipboard.shared.put(urls, cut: true)
    }

    func paste(into dir: URL? = nil, forceMove: Bool = false) {
        guard dir != nil || !isHomePage else { return }
        let contents = Clipboard.shared.contents()
        guard !contents.urls.isEmpty else { return }
        // Items already moved away (an earlier cut and paste, or a cancelled move) are skipped.
        let sources = contents.urls.filter { FileOps.itemExists($0) }
        guard !sources.isEmpty else {
            flash(contents.urls.count == 1 ? "The copied item no longer exists" : "The copied items no longer exist")
            return
        }
        let mode: TransferMode = contents.isCut || forceMove ? .move : .copy
        transfer(sources, into: dir ?? current, mode: mode) {
            if mode == .move { Clipboard.shared.clearCut() }
        }
    }

    /// Drag and drop: move within the same disk, copy to another disk; hold Option to copy.
    /// `mode` overrides that when the drop target already settled it with the drag's source.
    func drop(_ urls: [URL], into rawDir: URL, mode fixedMode: TransferMode? = nil) -> Bool {
        let dir = rawDir.normalizedFileURL
        if isHomePage && dir == current { return false }
        let sources = urls.map(\.normalizedFileURL).filter { $0 != dir }
        guard !sources.isEmpty else { return false }
        let forceCopy = NSEvent.modifierFlags.contains(.option)
        let mode: TransferMode = fixedMode ?? (!forceCopy && sources.allSatisfy { FileOps.sameVolume($0, dir) } ? .move : .copy)
        transfer(sources, into: dir, mode: mode)
        return true
    }

    func transfer(_ sources: [URL], into dir: URL, mode: TransferMode, then: (() -> Void)? = nil) {
        let items: [TransferItem]
        do {
            items = try FileOps.plan(sources: sources, into: dir, mode: mode) { count in
                Alerts.conflict(count: count, folder: dir.lastPathComponent)
            }
        } catch {
            Alerts.error(mode == .move ? "Can't move" : "Can't copy", error.localizedDescription)
            return
        }
        guard !items.isEmpty else { return }
        let what = items.count == 1 ? "“\(items[0].source.lastPathComponent)”" : Plural.items(items.count)
        let operation = FileOperation(kind: mode == .move ? .move : .copy,
                                      title: "\(mode == .move ? "Moving" : "Copying") \(what) to “\(dir.lastPathComponent)”",
                                      totalItems: items.count)
        // The copying runs in the background with a progress window (pause / cancel).
        OperationCenter.shared.start(operation, work: { progress in
            FileOps.execute(items, mode: mode, progress: progress)
        }) { [weak self] result in
            UndoCenter.shared.record(mode == .move ? "Move" : "Copy", result.steps)
            if !result.cancelled || mode == .copy { then?() }
            guard let self else { return }
            if result.cancelled { self.flash("\(mode == .move ? "Move" : "Copy") cancelled") }
            self.reload()
            let landed = Set(result.done).filter { $0.deletingLastPathComponent().normalizedFileURL == self.current }
            if !landed.isEmpty { self.selection = landed }
            if !result.failures.isEmpty {
                Alerts.error("Some items couldn't be \(mode == .move ? "moved" : "copied")",
                             result.failures.map { "\($0.url.lastPathComponent): \($0.message)" }.joined(separator: "\n"))
            }
        }
    }

    // MARK: Compress / extract

    func compress(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let destination = Archives.zipDestination(for: urls)
        let operation = FileOperation(kind: .compress, title: "Compressing to “\(destination.lastPathComponent)”",
                                      totalItems: urls.count)
        OperationCenter.shared.start(operation, work: { progress -> Error? in
            do { try Archives.compress(urls, to: destination, progress: progress); return nil } catch { return error }
        }) { [weak self] error in
            self?.finishArchive(error, created: destination, verb: "compress", title: "Compress")
        }
    }

    func extract(_ archive: URL) {
        let operation = FileOperation(kind: .extract, title: "Extracting “\(archive.lastPathComponent)”", totalItems: 1)
        OperationCenter.shared.start(operation, work: { progress -> Result<URL, Error> in
            Result { try Archives.extract(archive, progress: progress) }
        }) { [weak self] result in
            switch result {
            case .success(let created): self?.finishArchive(nil, created: created, verb: "extract", title: "Extract")
            case .failure(let error): self?.finishArchive(error, created: nil, verb: "extract", title: "Extract")
            }
        }
    }

    private func finishArchive(_ error: Error?, created: URL?, verb: String, title: String) {
        if let error {
            if error is CancellationError { flash("\(title) cancelled") } else {
                Alerts.error("Can't \(verb) “\(created?.lastPathComponent ?? "the item")”", error.localizedDescription)
            }
            reload()
            return
        }
        guard let created else { return }
        UndoCenter.shared.record(title, [.created(created)])
        reload()
        if created.deletingLastPathComponent().normalizedFileURL == current {
            selection = [created]
            selectionAnchor = created
        }
    }

    // MARK: File operations

    func trash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let result = FileOps.trash(urls)
        UndoCenter.shared.record("Delete", result.steps)
        reload()
        if !result.failures.isEmpty {
            Alerts.error("Some items couldn't be moved to the Trash",
                         result.failures.map { "\($0.url.lastPathComponent): \($0.message)" }.joined(separator: "\n"))
        }
        if !result.steps.isEmpty { flash("Moved \(Plural.items(result.steps.count)) to the Trash · ⌘Z to undo") }
    }

    func beginRename(_ url: URL? = nil) {
        guard let target = url ?? (selection.count == 1 ? selection.first : nil) else { return }
        selection = [target]
        renaming = target
    }

    func commitRename(_ url: URL, to name: String) {
        guard renaming == url else { return }
        renaming = nil
        do {
            let renamed = try FileOps.rename(url, to: name)
            if renamed != url.normalizedFileURL {
                UndoCenter.shared.record("Rename", [.moved(from: url.normalizedFileURL, to: renamed)])
                QuickAccess.shared.renamed(from: url, to: renamed)
                if let i = searchResults?.firstIndex(where: { $0.url == url }) {
                    searchResults?[i] = FileOps.entry(for: renamed)
                }
            }
            reload()
            selection = [renamed]
            selectionAnchor = renamed
        } catch {
            Alerts.error("Can't rename “\(url.lastPathComponent)”", error.localizedDescription)
        }
        listFocusRequest += 1
    }

    func cancelRename() {
        renaming = nil
        listFocusRequest += 1
    }

    func newFolder() { create("New folder") { try FileOps.createFolder(in: $0) } }
    func newTextFile() { create("New text document") { try FileOps.createTextFile(in: $0) } }

    private func create(_ title: String, _ make: (URL) throws -> URL) {
        guard !isHomePage else { return }
        do {
            let url = try make(current)
            UndoCenter.shared.record(title, [.created(url)])
            cancelSearch()
            reload()
            selection = [url]
            selectionAnchor = url
            renaming = url
        } catch {
            Alerts.error("Can't create the item", error.localizedDescription)
        }
    }

    func undo() {
        guard let result = UndoCenter.shared.undo() else { return }
        afterUndo(result, verb: "Undid")
    }

    func redo() {
        guard let result = UndoCenter.shared.redo() else { return }
        afterUndo(result, verb: "Redid")
    }

    private func afterUndo(_ result: (group: UndoGroup, restored: [URL]), verb: String) {
        reload()
        let here = Set(result.restored.map(\.normalizedFileURL)).filter { $0.deletingLastPathComponent().normalizedFileURL == current }
        if !here.isEmpty { selection = here }
        flash("\(verb) \(result.group.title.lowercased())")
    }

    func showProperties(_ urls: [URL]) {
        properties = PropertiesRequest(urls: urls.isEmpty ? [current] : urls)
    }

    func flash(_ message: String) {
        statusMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.statusMessage == message { self?.statusMessage = nil }
        }
    }

    // MARK: Keyboard (Explorer shortcuts; Ctrl and ⌘ both work)

    func handleKey(_ event: NSEvent, newWindow: () -> Void) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let cmd = mods.contains(.command) || mods.contains(.control)
        let shift = mods.contains(.shift)
        let opt = mods.contains(.option)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let hasSelection = listFocused && !selection.isEmpty

        switch event.keyCode {
        case 36, 76: // Return / Enter
            if opt && !cmd { showProperties(listFocused ? selectedURLs : []); return true }
            guard hasSelection, !cmd else { return false }
            open(selectedURLs)
            return true
        case 120: // F2
            guard hasSelection else { return false }
            beginRename()
            return true
        case 96: // F5
            reload()
            return true
        case 51, 117: // Delete / forward delete → Trash
            guard hasSelection, !opt, !event.isARepeat else { return false }
            trash(selectedURLs)
            return true
        case 123 where opt && !cmd: // Alt+Left
            goBack(); return true
        case 124 where opt && !cmd: // Alt+Right
            goForward(); return true
        case 126 where (opt && !cmd) || mods == .command: // Alt+Up, ⌘↑
            goUp(); return true
        case 125 where mods == .command && hasSelection: // ⌘↓ opens, like Finder
            open(selectedURLs); return true
        case let code where (123...126).contains(code) && viewMode != .details && !isHomePage && listFocused && mods.subtracting(.shift).isEmpty:
            let step = [123: -1, 124: 1, 125: gridColumns, 126: -gridColumns][Int(event.keyCode)] ?? 0
            moveSelection(by: step, extend: shift)
            return true
        default:
            break
        }

        // Ctrl+Shift+2 / 3 / 6: Large icons / Medium icons / Details (Explorer's view shortcuts).
        if cmd && shift, let mode = [19: ViewMode.largeIcons, 20: .mediumIcons, 22: .details][Int(event.keyCode)] {
            setViewMode(mode)
            return true
        }

        if opt && !cmd && key == "d" { isEditingAddress = true; return true } // Alt+D

        guard cmd else { return false }
        switch key {
        case "c":
            if shift {
                SystemActions.copyPaths(listFocused && !selection.isEmpty ? selectedURLs : [current])
                flash("Path copied")
                return true
            }
            guard hasSelection else { return false }
            copy(selectedURLs); return true
        case "x":
            guard hasSelection else { return false }
            cut(selectedURLs); return true
        case "v":
            paste(forceMove: opt); return true
        case "a":
            guard listFocused else { return false }
            selection = Set(visibleEntries.map(\.url)); return true
        case "z":
            if shift { redo() } else { undo() }
            return true
        case "y":
            redo(); return true
        case "n":
            if shift { newFolder(); return true }
            if mods.contains(.control) { newWindow(); return true }
            return false // ⌘N goes to the menu's New Window
        case "l":
            isEditingAddress = true; return true
        case "f", "e":
            searchFocusRequest += 1; return true
        case "r":
            reload(); return true
        case "[":
            goBack(); return true
        case "]":
            goForward(); return true
        case "i":
            showProperties(listFocused ? selectedURLs : []); return true
        default:
            return false
        }
    }
}

enum Plural {
    static func items(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }
}
