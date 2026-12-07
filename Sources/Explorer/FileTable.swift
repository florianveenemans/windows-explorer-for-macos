import AppKit
import ExplorerCore
import SwiftUI

/// The details view: Name, Date modified, Type, Size.
struct FileTable: View {
    @Bindable var state: BrowserState
    private var clipboard = Clipboard.shared
    @FocusState private var focused: Bool

    init(state: BrowserState) { self.state = state }

    var body: some View {
        let rows = state.visibleEntries
        Table(of: FileEntry.self, selection: $state.selection, sortOrder: state.sortOrderBinding,
              columnCustomization: $state.columnCustomization) {
            TableColumn("Name", value: \FileEntry.name, comparator: String.StandardComparator.localizedStandard) { entry in
                NameCell(entry: entry, state: state, isCut: clipboard.cutURLs.contains(entry.url))
            }
            .width(min: 180, ideal: 340)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            // Only shown while searching: where each result lives, relative to the searched folder.
            TableColumn("Folder", value: \FileEntry.parentPath, comparator: String.StandardComparator.localizedStandard) { entry in
                Text(relativeFolder(entry))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(.secondary)
                    .help(entry.parentPath)
            }
            .width(min: 100, ideal: 220)
            .customizationID("folder")
            .defaultVisibility(.hidden)

            TableColumn("Date modified", value: \FileEntry.modified) { entry in
                Text(entry.modified == .distantPast ? "" : entry.modified.formatted(date: .numeric, time: .shortened))
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150)
            .customizationID("modified")

            TableColumn("Type", value: \FileEntry.kind, comparator: String.StandardComparator.localizedStandard) { entry in
                Text(entry.kind)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 160)
            .customizationID("type")

            TableColumn("Size", value: \FileEntry.sortSize) { entry in
                Text(entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 90)
            .customizationID("size")
        } rows: {
            ForEach(rows) { entry in
                TableRow(entry)
                    .itemProvider { NSItemProvider(object: entry.url as NSURL) }
                    .dropDestination(for: URL.self) { urls in
                        // Dropping on a folder puts the items in it; on a file, in the current folder.
                        _ = state.drop(urls, into: entry.isFolder ? entry.url : state.current)
                    }
            }
        }
        .focused($focused)
        .contextMenu(forSelectionType: URL.self) { urls in
            if urls.isEmpty {
                BackgroundMenu(state: state)
            } else {
                ItemMenu(urls: state.visibleEntries.map(\.url).filter(urls.contains), state: state)
            }
        } primaryAction: { urls in
            state.open(state.visibleEntries.map(\.url).filter(urls.contains))
        }
        .dropDestination(for: URL.self) { urls, _ in
            state.drop(urls, into: state.current)
        }
        .background(EmptyAreaMenu(state: state))
        .background(TableDragBridge { state.visibleEntries.map(\.url) })
        .overlay {
            if rows.isEmpty {
                Text(state.isSearchActive ? (state.isSearching ? "Searching…" : "No items match your search.") : "This folder is empty.")
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: focused) { _, isFocused in state.listFocused = isFocused }
        .onChange(of: state.listFocusRequest) { focused = true }
        .onChange(of: state.isSearchActive, initial: true) { _, searching in
            state.columnCustomization[visibility: "folder"] = searching ? .visible : .hidden
        }
        // A search typed on Home opens this list: the search box keeps the focus.
        .onAppear { if !state.isSearchActive { focused = true } }
    }

    private func relativeFolder(_ entry: FileEntry) -> String {
        let root = state.current.path
        let parent = entry.parentPath
        if parent == root { return "." }
        return parent.hasPrefix(root + "/") ? String(parent.dropFirst(root.count + 1)) : parent
    }
}

struct NameCell: View {
    let entry: FileEntry
    let state: BrowserState
    let isCut: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.icon(for: entry.url))
            if state.renaming == entry.url {
                RenameField(entry: entry, state: state)
            } else {
                Text(entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        // Cut and hidden items are dimmed, like Explorer.
        .opacity(isCut || entry.isHidden ? 0.5 : 1)
    }
}

struct RenameField: View {
    let entry: FileEntry
    let state: BrowserState
    @State private var text: String
    @FocusState private var focused: Bool

    init(entry: FileEntry, state: BrowserState) {
        self.entry = entry
        self.state = state
        _text = State(initialValue: entry.name)
    }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onSubmit { state.commitRename(entry.url, to: text) }
            .onExitCommand { state.cancelRename() }
            .onChange(of: focused) { _, isFocused in
                // Clicking elsewhere keeps the new name, like Explorer.
                if !isFocused && state.renaming == entry.url { state.commitRename(entry.url, to: text) }
            }
            .onAppear {
                DispatchQueue.main.async {
                    focused = true
                    // Select the name without its extension, like Explorer.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
                        let name = entry.name as NSString
                        let base = entry.isFolder || name.pathExtension.isEmpty ? name : name.deletingPathExtension as NSString
                        editor.setSelectedRange(NSRange(location: 0, length: base.length))
                    }
                }
            }
    }
}

/// Right-click on one or more items.
struct ItemMenu: View {
    let urls: [URL]
    let state: BrowserState
    @Environment(\.openWindow) private var openWindow
    @Environment(WindowModel.self) private var window

    var body: some View {
        let single = urls.count == 1 ? FileOps.entry(for: urls[0]) : nil
        Button("Open") { state.open(urls) }
        if let single, single.isFolder {
            Button("Open in new tab") { window.newTab(single.url) }
            Button("Open in new window") { openWindow(value: WindowSpec.folder(single.url)) }
            PinButton(url: single.url)
        }
        if let single, !single.isFolder {
            Menu("Open with") {
                ForEach(SystemActions.apps(for: single.url), id: \.self) { app in
                    Button {
                        SystemActions.open(single.url, with: app)
                    } label: {
                        Label {
                            Text(FileManager.default.displayName(atPath: app.path))
                        } icon: {
                            Image(nsImage: IconCache.icon(for: app))
                        }
                    }
                }
                Divider()
                Button("Choose another app…") { SystemActions.chooseApp(for: single.url) }
            }
        }
        Divider()
        Button("Cut") { state.cut(urls) }
        Button("Copy") { state.copy(urls) }
        Button("Copy as path") { SystemActions.copyPaths(urls) }
        Divider()
        Button("Compress to ZIP file") { state.compress(urls) }
        if let single, Archives.isArchive(single.url) { Button("Extract all") { state.extract(single.url) } }
        Divider()
        if let single { Button("Rename") { state.beginRename(single.url) } }
        Button("Move to Trash") { state.trash(urls) }
        Divider()
        if let single { Button("Open in Terminal") { SystemActions.openInTerminal(single.url) } }
        if state.isSearchActive || state.isHomePage, let single { Button("Open file location") { state.navigate(to: single.url.deletingLastPathComponent(), select: [single.url]) } }
        Button("Show in Finder") { SystemActions.showInFinder(urls) }
        Divider()
        Button("Properties") { state.showProperties(urls) }
    }
}

/// Right-click on an empty part of the list.
struct BackgroundMenu: View {
    let state: BrowserState
    private var undo = UndoCenter.shared

    init(state: BrowserState) { self.state = state }

    var body: some View {
        Menu("View") { Picker("View", selection: state.viewModeBinding) { ViewModeItems() }.pickerStyle(.inline).labelsHidden() }
        Menu("Sort by") { SortItems(state: state) }
        Toggle("Show hidden items", isOn: state.showHiddenBinding)
        Button("Refresh") { state.reload() }
        Divider()
        Button("Paste") { state.paste() }
        if let title = undo.undoTitle { Button("Undo \(title)") { state.undo() } }
        if let title = undo.redoTitle { Button("Redo \(title)") { state.redo() } }
        Divider()
        Button("New folder") { state.newFolder() }
        Button("New text document") { state.newTextFile() }
        Divider()
        PinButton(url: state.current)
        Button("Open in Terminal") { SystemActions.openInTerminal(state.current) }
        Button("Copy path") { SystemActions.copyPaths([state.current]) }
        Divider()
        Button("Properties") { state.showProperties([state.current]) }
    }
}
