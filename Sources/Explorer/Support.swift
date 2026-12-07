import AppKit
import ExplorerCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: Quick access (pinned) + recently visited folders, shared by all windows

@Observable
final class QuickAccess {
    static let shared = QuickAccess()
    static let recentLimit = 20

    private(set) var pinned: [URL]
    private(set) var recent: [URL]

    private init() {
        let fm = FileManager.default
        let exists = { (u: URL) in fm.fileExists(atPath: u.path) }
        if let saved = Prefs.defaults.stringArray(forKey: "pinnedFolders") {
            pinned = saved.map { URL(fileURLWithPath: $0).normalizedFileURL }.filter(exists)
        } else {
            let defaults: [FileManager.SearchPathDirectory] = [.desktopDirectory, .downloadsDirectory, .documentDirectory, .picturesDirectory]
            pinned = defaults.compactMap { fm.urls(for: $0, in: .userDomainMask).first?.normalizedFileURL }.filter(exists)
        }
        recent = (Prefs.defaults.stringArray(forKey: "recentFolders") ?? [])
            .map { URL(fileURLWithPath: $0).normalizedFileURL }
            .filter(exists)
    }

    func isPinned(_ url: URL) -> Bool { pinned.contains(url.normalizedFileURL) }

    func pin(_ url: URL, at index: Int? = nil) {
        let u = url.normalizedFileURL
        if let existing = pinned.firstIndex(of: u) {
            guard let index else { return }
            pinned.remove(at: existing)
            pinned.insert(u, at: min(existing < index ? index - 1 : index, pinned.count))
        } else {
            pinned.insert(u, at: min(index ?? pinned.count, pinned.count))
        }
        save()
    }

    func unpin(_ url: URL) {
        pinned.removeAll { $0 == url.normalizedFileURL }
        save()
    }

    func movePinned(from offsets: IndexSet, to destination: Int) {
        pinned.move(fromOffsets: offsets, toOffset: destination)
        save()
    }

    func visited(_ url: URL) {
        let u = url.normalizedFileURL
        recent.removeAll { $0 == u }
        recent.insert(u, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        save()
    }

    func removeRecent(_ url: URL) {
        recent.removeAll { $0 == url.normalizedFileURL }
        save()
    }

    func clearRecent() {
        recent.removeAll()
        save()
    }

    /// Keeps pins and recents pointing at a folder after it is renamed in the app.
    func renamed(from old: URL, to new: URL) {
        let o = old.normalizedFileURL.path, n = new.normalizedFileURL.path
        func fix(_ u: URL) -> URL {
            if u.path == o { return URL(fileURLWithPath: n).normalizedFileURL }
            if u.path.hasPrefix(o + "/") { return URL(fileURLWithPath: n + u.path.dropFirst(o.count)).normalizedFileURL }
            return u
        }
        pinned = pinned.map(fix)
        recent = recent.map(fix)
        save()
    }

    private func save() {
        Prefs.defaults.set(pinned.map(\.path), forKey: "pinnedFolders")
        Prefs.defaults.set(recent.map(\.path), forKey: "recentFolders")
    }
}

// MARK: Settings

/// Explorer's settings. Scripted test runs (EXPLORER_DEBUG_SCRIPT) use their own set, so a test
/// never changes your pinned folders, Recent list or folder views.
enum Prefs {
    static let isScripted = ProcessInfo.processInfo.environment["EXPLORER_DEBUG_SCRIPT"] != nil
    static let defaults: UserDefaults = isScripted ? (UserDefaults(suiteName: "local.explorer-mac.scripted") ?? .standard) : .standard
}

// MARK: Clipboard with Explorer-style cut (works with Finder too)

@Observable
final class Clipboard {
    static let shared = Clipboard()
    private(set) var cutURLs: Set<URL> = []
    @ObservationIgnored private var cutChangeCount = -1

    func put(_ urls: [URL], cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls.map { $0 as NSURL })
        if cut {
            cutURLs = Set(urls.map(\.normalizedFileURL))
            cutChangeCount = pb.changeCount
        } else {
            clearCut()
        }
    }

    func contents() -> (urls: [URL], isCut: Bool) {
        let pb = NSPasteboard.general
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let isCut = pb.changeCount == cutChangeCount
        if !isCut && !cutURLs.isEmpty { clearCut() } // something else was copied since the cut
        return (urls.map(\.normalizedFileURL), isCut)
    }

    func clearCut() {
        cutURLs = []
        cutChangeCount = -1
    }
}

// MARK: Drag and drop helpers

/// Makes any folder label a drop target: drop files on it to move (or copy) them there.
struct FolderDropTarget: ViewModifier {
    let url: URL
    let state: BrowserState
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(targeted ? 0.3 : 0)))
            .dropDestination(for: URL.self) { urls, _ in
                state.drop(urls, into: url)
            } isTargeted: { targeted = $0 }
    }
}

extension View {
    func folderDropTarget(_ url: URL, state: BrowserState) -> some View {
        modifier(FolderDropTarget(url: url, state: state))
    }
}

enum DropLoader {
    /// Reads the file URLs out of dropped items, then calls back on the main thread.
    static func fileURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url.normalizedFileURL)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(urls) }
    }
}

// MARK: Icons

enum IconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for url: URL, size: CGFloat = 16) -> NSImage {
        let key = "\(Int(size))|\(url.path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: size, height: size)
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: Dialogs

enum Alerts {
    static func error(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    static func conflict(count: Int, folder: String) -> ConflictChoice {
        let alert = NSAlert()
        alert.messageText = count == 1
            ? "“\(folder)” already has an item with this name"
            : "“\(folder)” already has \(count) items with the same names"
        alert.informativeText = "Replaced items are moved to the Trash."
        alert.addButton(withTitle: "Keep both")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .keepBoth
        case .alertSecondButtonReturn: return .replace
        default: return .skip
        }
    }
}

// MARK: System actions

enum SystemActions {
    static func openInTerminal(_ url: URL) {
        let dir = FileOps.isFolder(url) ? url : url.deletingLastPathComponent()
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func showInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func copyPaths(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    static func apps(for url: URL) -> [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: url)
    }

    static func open(_ url: URL, with app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func chooseApp(for url: URL) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Open"
        panel.message = "Choose an app to open “\(url.lastPathComponent)”"
        if panel.runModal() == .OK, let app = panel.url { open(url, with: app) }
    }

    static func isEjectable(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey])
        return v?.volumeIsEjectable == true || v?.volumeIsRemovable == true || v?.volumeIsLocal == false
    }

    static func eject(_ url: URL) {
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch {
            Alerts.error("Can't eject “\(url.lastPathComponent)”", error.localizedDescription)
        }
    }
}

// MARK: Folder watcher (auto refresh when files change elsewhere)

final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init?(url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link, .attrib], queue: .main)
        source.setEventHandler { [weak self] in
            self?.pending?.cancel()
            let work = DispatchWorkItem(block: onChange)
            self?.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }
}

// MARK: Window-level key handling

/// Routes key presses in this window to `handler`, except while a text field is being edited.
struct KeyMonitor: NSViewRepresentable {
    let handler: (NSEvent, NSWindow?) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.handler = handler
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handler = handler
    }

    final class MonitorView: NSView {
        var handler: ((NSEvent, NSWindow?) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isKeyWindow || DebugDriver.isRunning,
                      window.attachedSheet == nil, !(window.firstResponder is NSText) else { return event }
                return self.handler?(event, window) == true ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
