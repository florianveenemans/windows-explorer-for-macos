import AppKit
import ExplorerCore
import SwiftUI

struct RecentFile: Identifiable, Hashable {
    var id: URL { entry.url }
    let entry: FileEntry
    let lastUsed: Date
}

/// Recently opened files, from the same Spotlight data as Finder's Recents.
@Observable
final class RecentFiles {
    static let shared = RecentFiles()
    static let limit = 60

    private(set) var items: [RecentFile] = []
    private(set) var isLoading = false
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var observer: NSObjectProtocol?

    func refresh() {
        query?.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        let query = NSMetadataQuery()
        let since = Date().addingTimeInterval(-60 * 86400) // last 60 days
        query.predicate = NSPredicate(format: "kMDItemLastUsedDate >= %@", since as NSDate)
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query,
                                                          queue: .main) { [weak self] _ in self?.collect() }
        self.query = query
        isLoading = true
        query.start()
    }

    private func collect() {
        guard let query else { return }
        query.disableUpdates()
        var found: [RecentFile] = []
        for i in 0..<min(query.resultCount, 400) {
            guard found.count < Self.limit,
                  let item = query.result(at: i) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  let used = item.value(forAttribute: "kMDItemLastUsedDate") as? Date,
                  Self.isUserFile(path) else { continue }
            let entry = FileOps.entry(for: URL(fileURLWithPath: path))
            guard !entry.isFolder, !entry.isPackage, FileManager.default.fileExists(atPath: path) else { continue }
            found.append(RecentFile(entry: entry, lastUsed: used))
        }
        query.stop()
        items = found
        isLoading = false
    }

    /// Skips app internals, hidden folders, the Trash and files inside packages.
    private static func isUserFile(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        if parts.contains(where: { $0.hasPrefix(".") }) { return false }
        if path.contains("/Library/") { return false }
        if parts.dropLast().contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".bundle") || $0.hasSuffix(".photoslibrary") }) { return false }
        return true
    }
}

/// Explorer's Home: pinned folders as tiles, then recently opened files.
struct HomeView: View {
    @Bindable var state: BrowserState
    private var quick = QuickAccess.shared
    private var recent = RecentFiles.shared
    @FocusState private var focused: Bool

    init(state: BrowserState) { self.state = state }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Quick access")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(quick.pinned, id: \.self) { url in
                    PinnedTile(url: url, state: state)
                }
            }
            .padding(.horizontal, 16)

            sectionTitle("Recent files")
            Table(of: RecentFile.self, selection: $state.selection) {
                TableColumn("Name") { item in
                    NameCell(entry: item.entry, state: state, isCut: false)
                }
                .width(min: 200, ideal: 360)
                TableColumn("Date accessed") { item in
                    Text(item.lastUsed.formatted(date: .numeric, time: .shortened)).foregroundStyle(.secondary)
                }
                .width(min: 110, ideal: 150)
                TableColumn("Location") { item in
                    Text(Self.abbreviate(item.entry.parentPath))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(.secondary)
                        .help(item.entry.parentPath)
                }
                .width(min: 120, ideal: 300)
            } rows: {
                ForEach(recent.items) { item in
                    TableRow(item).itemProvider { NSItemProvider(object: item.entry.url as NSURL) }
                }
            }
            .focused($focused)
            .background(TableDragBridge { recent.items.map(\.entry.url) })
            .contextMenu(forSelectionType: URL.self) { urls in
                if !urls.isEmpty { ItemMenu(urls: state.visibleEntries.map(\.url).filter(urls.contains), state: state) }
            } primaryAction: { urls in
                state.open(Array(urls))
            }
            .overlay {
                if recent.items.isEmpty {
                    Text(recent.isLoading ? "Loading…" : "Files you open will show up here.")
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: focused) { _, isFocused in state.listFocused = isFocused }
            .onChange(of: state.listFocusRequest) { focused = true }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)
    }

    static func abbreviate(_ path: String) -> String {
        let home = BrowserState.homeFolder.path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

private struct PinnedTile: View {
    let url: URL
    let state: BrowserState
    @State private var hovering = false
    @State private var targeted = false

    var body: some View {
        Button { state.navigate(to: url) } label: {
            HStack(spacing: 10) {
                Image(nsImage: IconCache.icon(for: url, size: 36))
                VStack(alignment: .leading, spacing: 2) {
                    Text(FileManager.default.displayName(atPath: url.path)).lineLimit(1)
                    Text(HomeView.abbreviate(url.deletingLastPathComponent().path))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 0)
                Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(targeted ? 0.14 : (hovering ? 0.08 : 0.04)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: targeted ? 2 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(url.path)
        .contextMenu { FolderMenu(url: url, state: state) }
        .dropDestination(for: URL.self) { urls, _ in
            state.drop(urls, into: url)
        } isTargeted: { targeted = $0 }
    }
}
