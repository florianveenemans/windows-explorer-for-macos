import ExplorerCore
import SwiftUI

/// The Explorer command bar: New, Cut, Copy, Paste, Rename, Delete, Sort, View, More.
struct CommandBar: View {
    let state: BrowserState
    let model: WindowModel
    private var undo = UndoCenter.shared

    init(state: BrowserState, model: WindowModel) {
        self.state = state
        self.model = model
    }

    var body: some View {
        let selected = state.selectedURLs
        HStack(spacing: 2) {
            Menu {
                Button("Folder") { state.newFolder() }
                Button("Text document") { state.newTextFile() }
            } label: {
                Label("New", systemImage: "plus.circle")
            }
            .modifier(BarMenu())
            .disabled(state.isHomePage)
            .help("Create a new item (⌘⇧N for a folder)")

            BarDivider()

            BarButton(symbol: "scissors", help: "Cut (⌘X)", disabled: selected.isEmpty) { state.cut(selected) }
            BarButton(symbol: "doc.on.doc", help: "Copy (⌘C)", disabled: selected.isEmpty) { state.copy(selected) }
            BarButton(symbol: "doc.on.clipboard", help: "Paste (⌘V)", disabled: state.isHomePage) { state.paste() }
            BarButton(symbol: "character.cursor.ibeam", help: "Rename (F2)", disabled: selected.count != 1) { state.beginRename() }
            BarButton(symbol: "trash", help: "Move to Trash (Delete)", disabled: selected.isEmpty) { state.trash(selected) }

            BarDivider()

            Menu {
                SortItems(state: state)
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .modifier(BarMenu())
            .disabled(state.isHomePage)

            Menu {
                Picker("Layout", selection: state.viewModeBinding) { ViewModeItems() }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .disabled(state.isHomePage)
                Divider()
                Toggle("Preview pane (⌥P)", isOn: model.showPreviewBinding)
                Toggle("Hidden items", isOn: state.showHiddenBinding)
            } label: {
                Label("View", systemImage: state.viewMode.symbol)
            }
            .modifier(BarMenu())

            BarDivider()

            Menu {
                Button(undo.undoTitle.map { "Undo \($0)" } ?? "Undo") { state.undo() }
                    .disabled(undo.undoTitle == nil)
                Button(undo.redoTitle.map { "Redo \($0)" } ?? "Redo") { state.redo() }
                    .disabled(undo.redoTitle == nil)
                Divider()
                Button("Compress to ZIP file") { state.compress(selected) }
                    .disabled(selected.isEmpty)
                if selected.count == 1, Archives.isArchive(selected[0]) {
                    Button("Extract all") { state.extract(selected[0]) }
                }
                Divider()
                Button("Copy path") {
                    SystemActions.copyPaths(selected.isEmpty ? [state.current] : selected)
                    state.flash("Path copied")
                }
                PinButton(url: state.current)
                Button("Open in Terminal") { SystemActions.openInTerminal(state.current) }
                Button("Show in Finder") { SystemActions.showInFinder(selected.isEmpty ? [state.current] : selected) }
                Divider()
                Button("Select all") { state.selection = Set(state.visibleEntries.map(\.url)) }
                Button("Select none") { state.selection = [] }
                Divider()
                Button("Properties") { state.showProperties(selected) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .modifier(BarMenu())
            .help("More")

            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }
}

struct ViewModeItems: View {
    var body: some View {
        ForEach(ViewMode.allCases) { mode in
            Label(mode.title, systemImage: mode.symbol).tag(mode)
        }
    }
}

struct SortItems: View {
    let state: BrowserState

    var body: some View {
        Picker("Sort by", selection: Binding(get: { state.sortField },
                                             set: { state.setSort($0, ascending: state.sortAscending) })) {
            ForEach(SortField.allCases.filter { $0 != .folder || state.isSearchActive }) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Picker("Order", selection: Binding(get: { state.sortAscending },
                                           set: { state.setSort(state.sortField, ascending: $0) })) {
            Text("Ascending").tag(true)
            Text("Descending").tag(false)
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

private struct BarButton: View {
    let symbol: String
    let help: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .disabled(disabled)
        .help(help)
    }
}

private struct BarMenu: ViewModifier {
    func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 26)
    }
}

private struct BarDivider: View {
    var body: some View {
        Divider().frame(height: 18).padding(.horizontal, 4)
    }
}

/// "Copying… 45%" in the status bar while something runs; click to show the progress window.
private struct OperationsBadge: View {
    private var center = OperationCenter.shared

    var body: some View {
        if let first = center.operations.first {
            Button { center.showWindow() } label: {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(first.verb + (first.fraction.map { " \(Int($0 * 100))%" } ?? "…")
                         + (center.operations.count > 1 ? " · \(center.operations.count) operations" : ""))
                }
            }
            .buttonStyle(.plain)
            .help("Show progress")
        }
    }
}

struct StatusBar: View {
    let state: BrowserState

    var body: some View {
        let visible = state.visibleEntries
        let selected = visible.filter { state.selection.contains($0.url) }
        let bytes = selected.compactMap(\.size).reduce(0, +)
        HStack(spacing: 14) {
            if state.isHomePage {
                Text("\(visible.count) recent \(visible.count == 1 ? "file" : "files")")
            } else if state.isSearchActive {
                let capped = visible.count >= BrowserState.searchLimit
                Text("\(capped ? "\(BrowserState.searchLimit)+" : "\(visible.count)") \(visible.count == 1 ? "result" : "results")")
                if state.isSearching { Text("Searching subfolders…") }
            } else {
                Text(Plural.items(visible.count))
            }
            if !selected.isEmpty {
                Text("\(Plural.items(selected.count)) selected")
                if bytes > 0 { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
            }
            Spacer()
            if let message = state.statusMessage {
                Text(message)
            }
            OperationsBadge()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
    }
}
