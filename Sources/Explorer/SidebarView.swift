import AppKit
import Combine
import ExplorerCore
import SwiftUI

/// A folder in the "This Mac" tree. Subfolders load the first time they are needed.
final class FolderNode: Identifiable, Hashable {
    let url: URL
    let title: String
    var id: URL { url }
    private var cache: [FolderNode]?

    init(url: URL, title: String? = nil) {
        self.url = url.normalizedFileURL
        self.title = title ?? FileManager.default.displayName(atPath: url.path)
    }

    var children: [FolderNode]? {
        if cache == nil { cache = FileOps.subfolders(of: url).map { FolderNode(url: $0) } }
        return cache!.isEmpty ? nil : cache
    }

    static func == (a: FolderNode, b: FolderNode) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }

    static func roots() -> [FolderNode] {
        let fm = FileManager.default
        var roots = [FolderNode(url: fm.homeDirectoryForCurrentUser)]
        let iCloud = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: iCloud.path) { roots.append(FolderNode(url: iCloud, title: "iCloud Drive")) }
        roots.append(FolderNode(url: URL(fileURLWithPath: "/Applications")))
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: [.skipHiddenVolumes]) ?? []
        for volume in volumes {
            let name = (try? volume.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
            roots.append(FolderNode(url: volume, title: name))
        }
        return roots
    }
}

struct SidebarView: View {
    let state: BrowserState
    private var quick = QuickAccess.shared
    @State private var selection: String?
    @State private var roots = FolderNode.roots()

    init(state: BrowserState) { self.state = state }

    private let mountChanges = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
        .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification))

    var body: some View {
        List(selection: $selection) {
            Section {
                Label {
                    Text("Home")
                } icon: {
                    Image(systemName: "house")
                }
                .tag("home")
            }

            Section("Quick access") {
                ForEach(quick.pinned, id: \.self) { url in
                    SidebarLabel(url: url, pinned: true)
                        .folderDropTarget(url, state: state)
                        .tag("pin:" + url.path)
                        .contextMenu { FolderMenu(url: url, state: state) }
                }
                .onMove { quick.movePinned(from: $0, to: $1) }
                // Drop a folder between the pinned items to pin it there, like Explorer.
                .onInsert(of: [.fileURL]) { index, providers in
                    DropLoader.fileURLs(from: providers) { urls in
                        for url in urls.reversed() where FileOps.isFolder(url) { quick.pin(url, at: index) }
                    }
                }
            }

            if !quick.recent.isEmpty {
                Section("Recent") {
                    ForEach(Array(quick.recent.prefix(8)), id: \.self) { url in
                        SidebarLabel(url: url)
                            .folderDropTarget(url, state: state)
                            .tag("recent:" + url.path)
                            .contextMenu {
                                FolderMenu(url: url, state: state)
                                Divider()
                                Button("Remove from Recent") { quick.removeRecent(url) }
                                Button("Clear Recent") { quick.clearRecent() }
                            }
                    }
                }
            }

            Section("This Mac") {
                OutlineGroup(roots, children: \.children) { node in
                    SidebarLabel(url: node.url, title: node.title)
                        .folderDropTarget(node.url, state: state)
                        .tag("tree:" + node.url.path)
                        .contextMenu {
                            FolderMenu(url: node.url, state: state)
                            if node.url.path.hasPrefix("/Volumes/"), SystemActions.isEjectable(node.url) {
                                Divider()
                                Button("Eject") { SystemActions.eject(node.url) }
                            }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: selection) { _, tag in
            guard let tag else { return }
            if tag == "home" {
                if !state.isHomePage { state.showHome() }
                return
            }
            guard let colon = tag.firstIndex(of: ":") else { return }
            let url = URL(fileURLWithPath: String(tag[tag.index(after: colon)...])).normalizedFileURL
            if url != state.current || state.isHomePage { state.navigate(to: url) }
        }
        .onChange(of: state.location, initial: true) { _, _ in syncSelection() }
        .onChange(of: state.id) { syncSelection() }
        .onReceive(mountChanges) { _ in roots = FolderNode.roots() }
        // Subfolders are read once per node: read them again when folders may have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in roots = FolderNode.roots() }
        .onReceive(NotificationCenter.default.publisher(for: .explorerFilesChanged)) { _ in roots = FolderNode.roots() }
        .onChange(of: state.entries.filter(\.isFolder).map(\.url)) { roots = FolderNode.roots() }
    }

    /// Highlight Home on the Home page; drop a folder highlight once you browse elsewhere.
    private func syncSelection() {
        if state.isHomePage {
            selection = "home"
        } else if let tag = selection {
            let colon = tag.firstIndex(of: ":")
            if tag == "home" || colon.map({ String(tag[tag.index(after: $0)...]) }) != state.current.path { selection = nil }
        }
    }
}

struct SidebarLabel: View {
    let url: URL
    var title: String? = nil
    var pinned = false

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.icon(for: url))
            Text(title ?? FileManager.default.displayName(atPath: url.path))
                .lineLimit(1)
                .truncationMode(.tail)
            if pinned {
                Spacer(minLength: 4)
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
        }
        .help(url.path)
    }
}

/// Right-click menu for a folder anywhere in the sidebar.
struct FolderMenu: View {
    let url: URL
    let state: BrowserState
    private var quick = QuickAccess.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(WindowModel.self) private var window

    init(url: URL, state: BrowserState) {
        self.url = url
        self.state = state
    }

    var body: some View {
        Button("Open") { state.navigate(to: url) }
        Button("Open in new tab") { window.newTab(url) }
        Button("Open in new window") { openWindow(value: WindowSpec.folder(url)) }
        PinButton(url: url)
        Divider()
        Button("Paste") {
            state.paste(into: url)
        }
        Button("Copy as path") { SystemActions.copyPaths([url]) }
        Divider()
        Button("Open in Terminal") { SystemActions.openInTerminal(url) }
        Button("Show in Finder") { SystemActions.showInFinder([url]) }
        Divider()
        Button("Properties") { state.showProperties([url]) }
    }
}

struct PinButton: View {
    let url: URL
    private var quick = QuickAccess.shared

    init(url: URL) { self.url = url }

    var body: some View {
        if quick.isPinned(url) {
            Button("Unpin from Quick access") { quick.unpin(url) }
        } else {
            Button("Pin to Quick access") { quick.pin(url) }
        }
    }
}
