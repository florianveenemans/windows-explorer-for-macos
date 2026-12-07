import Foundation

public extension URL {
    /// One canonical form for file URLs (standardized, no trailing slash), so the same
    /// folder always compares equal no matter where the URL came from.
    var normalizedFileURL: URL { URL(fileURLWithPath: standardizedFileURL.path, isDirectory: false) }
}

public struct FileEntry: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    /// A folder you can browse into (packages such as .app are treated as files).
    public let isFolder: Bool
    public let isPackage: Bool
    public let isHidden: Bool
    public let size: Int64?
    public let modified: Date
    public let created: Date?
    public let kind: String

    public var sortSize: Int64 { size ?? -1 }
    public var parentPath: String { url.deletingLastPathComponent().path }

    public init(url: URL, name: String, isFolder: Bool, isPackage: Bool, isHidden: Bool,
                size: Int64?, modified: Date, created: Date?, kind: String) {
        self.url = url
        self.name = name
        self.isFolder = isFolder
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.size = size
        self.modified = modified
        self.created = created
        self.kind = kind
    }
}

public enum TransferMode { case copy, move }
public enum ConflictChoice { case replace, skip, keepBoth }

public struct TransferItem: Equatable {
    public let source: URL
    public let destination: URL
    public let replaceExisting: Bool
}

public struct Failure {
    public let url: URL
    public let message: String
}

public struct TransferResult {
    public var done: [URL] = []
    public var failures: [Failure] = []
    /// What happened, for undo.
    public var steps: [UndoStep] = []
    /// Stopped by the user; finished items stay, the item in progress is removed.
    public var cancelled = false
}

public struct TrashResult {
    public var steps: [UndoStep] = []
    public var failures: [Failure] = []
}

public struct SizeInfo: Sendable {
    public var bytes: Int64 = 0
    public var files = 0
    public var folders = 0
}

public enum FileOpError: LocalizedError, Equatable {
    case missing(String)
    case destinationInsideSource(String)
    case wouldReplaceSource(String)
    case emptyName
    case invalidName
    case nameExists(String)
    case couldNotCreate(String)

    public var errorDescription: String? {
        switch self {
        case .missing(let n): return "“\(n)” no longer exists."
        case .destinationInsideSource(let n): return "The destination folder is inside “\(n)”."
        case .wouldReplaceSource(let n): return "“\(n)” contains the items you are moving, so it can't be replaced."
        case .emptyName: return "You must type a file name."
        case .invalidName: return "A file name can't contain “/” or “:”."
        case .nameExists(let n): return "There is already an item named “\(n)” in this folder."
        case .couldNotCreate(let n): return "“\(n)” could not be created."
        }
    }
}

public enum FileOps {
    static let entryKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey,
    ]

    // MARK: Listing

    public static func list(_ dir: URL, showHidden: Bool, fm: FileManager = .default) throws -> [FileEntry] {
        let urls = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(entryKeys),
                                              options: showHidden ? [] : [.skipsHiddenFiles])
        return urls.map(entry(for:))
    }

    public static func entry(for raw: URL) -> FileEntry {
        let v = try? raw.resourceValues(forKeys: entryKeys)
        let isPackage = v?.isPackage ?? false
        var isDir = v?.isDirectory ?? false
        if v?.isSymbolicLink == true,
           let t = try? raw.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
            isDir = (t.isDirectory ?? false) && !(t.isPackage ?? false)
        }
        let isFolder = isDir && !isPackage
        return FileEntry(
            url: raw.normalizedFileURL,
            name: raw.lastPathComponent,
            isFolder: isFolder,
            isPackage: isPackage,
            isHidden: (v?.isHidden ?? false) || raw.lastPathComponent.hasPrefix("."),
            size: (v?.isDirectory == true || isDir) ? nil : Int64(v?.fileSize ?? 0),
            modified: v?.contentModificationDate ?? .distantPast,
            created: v?.creationDate,
            kind: v?.localizedTypeDescription ?? (isFolder ? "Folder" : "File")
        )
    }

    public static func isFolder(_ url: URL) -> Bool { entry(for: url).isFolder }

    /// Visible subfolders, sorted like the file list.
    public static func subfolders(of dir: URL, fm: FileManager = .default) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys),
                                                     options: [.skipsHiddenFiles]) else { return [] }
        return urls
            .filter { u in
                let v = try? u.resourceValues(forKeys: keys)
                return v?.isDirectory == true && v?.isPackage != true
            }
            .map(\.normalizedFileURL)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: Paths

    public static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func isSameOrDescendant(_ child: URL, of parent: URL) -> Bool {
        let c = child.resolvingSymlinksInPath().standardizedFileURL.path
        let p = parent.resolvingSymlinksInPath().standardizedFileURL.path
        if c == p { return true }
        return c.hasPrefix(p.hasSuffix("/") ? p : p + "/")
    }

    /// Drops items that sit inside another item of the list (search results can hold a folder and
    /// its own files): acting on the folder already covers them.
    public static func topLevel(_ urls: [URL]) -> [URL] {
        let paths = Set(urls.map { $0.normalizedFileURL.path })
        var seen = Set<String>()
        return urls.filter { url in
            let path = url.normalizedFileURL.path
            guard seen.insert(path).inserted else { return false }
            var parent = (path as NSString).deletingLastPathComponent
            while parent != "/" && !parent.isEmpty {
                if paths.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    /// Whether `dir` is `item` itself or inside it. A symlink counts as the link, not as the folder
    /// it points to: copying a link into its own target is fine.
    static func isInsideItem(_ dir: URL, item: URL) -> Bool {
        let resolvedItem = item.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(item.lastPathComponent).standardizedFileURL.path
        let d = dir.resolvingSymlinksInPath().standardizedFileURL.path
        return d == resolvedItem || d.hasPrefix(resolvedItem + "/")
    }

    /// Like `fileExists`, but a symlink whose target is gone still counts as an item.
    public static func itemExists(_ url: URL, fm: FileManager = .default) -> Bool {
        fm.fileExists(atPath: url.path) || (try? fm.attributesOfItem(atPath: url.path)) != nil
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = (try? a.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let kb = (try? b.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        guard let ka, let kb else { return false }
        return ka.isEqual(kb)
    }

    // MARK: Naming

    /// Splits a name into base and extension. Plain folders never have an extension.
    public static func splitName(_ url: URL) -> (base: String, ext: String) {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if v?.isDirectory == true && v?.isPackage != true { return (url.lastPathComponent, "") }
        let ext = url.pathExtension
        return ext.isEmpty ? (url.lastPathComponent, "") : (url.deletingPathExtension().lastPathComponent, ext)
    }

    /// "Name", then "Name (2)", "Name (3)", ... until `isTaken` says no.
    public static func uniqueURL(in dir: URL, baseName: String, ext: String, isTaken: (URL) -> Bool) -> URL {
        var n = 1
        while true {
            let name = n == 1 ? baseName : "\(baseName) (\(n))"
            let url = dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            if !isTaken(url) { return url }
            n += 1
        }
    }

    public static func uniqueURL(in dir: URL, baseName: String, ext: String, fm: FileManager = .default) -> URL {
        uniqueURL(in: dir, baseName: baseName, ext: ext, isTaken: { fm.fileExists(atPath: $0.path) })
    }

    // MARK: Copy / move

    /// Works out where each source goes. Same folder + copy gives "Name - Copy";
    /// name clashes elsewhere are resolved once for the whole batch via `resolveConflicts`.
    public static func plan(sources: [URL], into rawDir: URL, mode: TransferMode, fm: FileManager = .default,
                            resolveConflicts: (Int) -> ConflictChoice) throws -> [TransferItem] {
        let dir = rawDir.normalizedFileURL
        var reserved = Set<String>()
        var items: [TransferItem] = []
        var conflicts: [(source: URL, destination: URL)] = []

        func taken(_ u: URL) -> Bool {
            itemExists(u, fm: fm) || reserved.contains(u.lastPathComponent.lowercased())
        }
        func add(_ src: URL, _ dest: URL, replace: Bool = false) {
            reserved.insert(dest.lastPathComponent.lowercased())
            items.append(TransferItem(source: src, destination: dest, replaceExisting: replace))
        }

        for raw in topLevel(sources) {
            let src = raw.normalizedFileURL
            guard itemExists(src, fm: fm) else { throw FileOpError.missing(src.lastPathComponent) }
            if isInsideItem(dir, item: src) { throw FileOpError.destinationInsideSource(src.lastPathComponent) }

            if samePath(src.deletingLastPathComponent(), dir) {
                guard mode == .copy else { continue } // moving into its own folder: nothing to do
                let (base, ext) = splitName(src)
                add(src, uniqueURL(in: dir, baseName: "\(base) - Copy", ext: ext, isTaken: taken))
                continue
            }
            let dest = dir.appendingPathComponent(src.lastPathComponent)
            if taken(dest) { conflicts.append((src, dest)) } else { add(src, dest) }
        }

        guard !conflicts.isEmpty else { return items }
        switch resolveConflicts(conflicts.count) {
        case .skip:
            break
        case .replace:
            for (src, dest) in conflicts {
                if isSameOrDescendant(src, of: dest) { throw FileOpError.wouldReplaceSource(dest.lastPathComponent) }
                if reserved.contains(dest.lastPathComponent.lowercased()) {
                    // Two sources with the same name: never let the second replace the first.
                    let (base, ext) = splitName(src)
                    add(src, uniqueURL(in: dir, baseName: base, ext: ext, isTaken: taken))
                } else {
                    add(src, dest, replace: true)
                }
            }
        case .keepBoth:
            for (src, _) in conflicts {
                let (base, ext) = splitName(src)
                add(src, uniqueURL(in: dir, baseName: base, ext: ext, isTaken: taken))
            }
        }
        return items
    }

    /// Runs a plan. Items being replaced are moved to the Trash first (never deleted outright).
    /// `trasher` returns where the item ended up, so the replace can be undone.
    /// With `progress`, bytes are reported as they are copied and pause/cancel are honoured.
    public static func execute(_ items: [TransferItem], mode: TransferMode, fm: FileManager = FileManager(),
                               trasher: ((URL) throws -> URL)? = nil, progress: TransferProgress? = nil) -> TransferResult {
        let toTrash = trasher ?? { try moveToTrash($0, fm: fm) }
        var result = TransferResult()

        // A move within one disk is an instant rename; anything else really copies bytes.
        let needsCopy = items.map { mode == .copy || !sameVolume($0.source, $0.destination.deletingLastPathComponent()) }
        var sizes: [Int64] = []
        if let progress {
            progress.setCurrent("Calculating…")
            sizes = zip(items, needsCopy).map { item, copy in copy ? sizeInfo(of: [item.source], fm: fm).bytes : 0 }
            progress.setTotal(sizes.reduce(0, +))
        }

        for (index, item) in items.enumerated() {
            if progress?.waitWhilePaused() == true {
                result.cancelled = true
                break
            }
            progress?.setCurrent(item.source.lastPathComponent)
            var replaced: URL? // where the item being replaced went in the Trash
            do {
                if item.replaceExisting && itemExists(item.destination, fm: fm) {
                    let trashed = try toTrash(item.destination)
                    replaced = trashed
                    result.steps.append(.moved(from: item.destination.normalizedFileURL, to: trashed))
                }
                if needsCopy[index] {
                    if let progress {
                        try copyWithProgress(item.source, to: item.destination, progress: progress)
                    } else {
                        try fm.copyItem(at: item.source, to: item.destination)
                    }
                    if mode == .move {
                        do {
                            try fm.removeItem(at: item.source)
                        } catch {
                            // The copy is there but the original stays: keep the copy undoable.
                            result.steps.append(.created(item.destination.normalizedFileURL))
                            result.failures.append(Failure(url: item.source, message: "Copied, but the original couldn't be removed: \(error.localizedDescription)"))
                            progress?.itemFinished(bytes: sizes.isEmpty ? 0 : sizes[index])
                            continue
                        }
                    }
                } else {
                    try fm.moveItem(at: item.source, to: item.destination)
                }
                result.steps.append(mode == .copy
                    ? .created(item.destination.normalizedFileURL)
                    : .moved(from: item.source.normalizedFileURL, to: item.destination.normalizedFileURL))
                result.done.append(item.destination.normalizedFileURL)
                progress?.itemFinished(bytes: sizes.isEmpty ? 0 : sizes[index])
            } catch is CancellationError {
                restore(replaced, to: item.destination, steps: &result.steps, fm: fm)
                result.cancelled = true
                break
            } catch {
                restore(replaced, to: item.destination, steps: &result.steps, fm: fm)
                result.failures.append(Failure(url: item.source, message: error.localizedDescription))
                progress?.itemFinished(bytes: sizes.isEmpty ? 0 : sizes[index])
            }
        }
        return result
    }

    /// The copy or move that was to replace an item failed: put that item back from the Trash.
    private static func restore(_ trashed: URL?, to destination: URL, steps: inout [UndoStep], fm: FileManager) {
        guard let trashed, !itemExists(destination, fm: fm), (try? fm.moveItem(at: trashed, to: destination)) != nil else { return }
        steps.removeAll { $0 == .moved(from: destination.normalizedFileURL, to: trashed) }
    }

    // MARK: Other operations

    /// Moves an item to the Trash and returns its new location there.
    public static func moveToTrash(_ url: URL, fm: FileManager = .default) throws -> URL {
        var landed: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &landed)
        return ((landed as URL?) ?? url).normalizedFileURL
    }

    public static func trash(_ urls: [URL], fm: FileManager = .default,
                             trasher: ((URL) throws -> URL)? = nil) -> TrashResult {
        let toTrash = trasher ?? { try moveToTrash($0, fm: fm) }
        var result = TrashResult()
        for url in topLevel(urls) {
            do {
                let trashed = try toTrash(url)
                result.steps.append(.moved(from: url.normalizedFileURL, to: trashed))
            } catch {
                result.failures.append(Failure(url: url, message: error.localizedDescription))
            }
        }
        return result
    }

    /// Moves or renames, including case-only renames on case-insensitive disks.
    public static func move(_ from: URL, to: URL, fm: FileManager = .default) throws {
        let sameFolder = samePath(from.deletingLastPathComponent(), to.deletingLastPathComponent())
        if sameFolder && from.lastPathComponent != to.lastPathComponent
            && from.lastPathComponent.lowercased() == to.lastPathComponent.lowercased() {
            let tmp = from.deletingLastPathComponent().appendingPathComponent(".rename-\(UUID().uuidString)")
            try fm.moveItem(at: from, to: tmp)
            do { try fm.moveItem(at: tmp, to: to) } catch {
                try? fm.moveItem(at: tmp, to: from)
                throw error
            }
            return
        }
        try fm.moveItem(at: from, to: to)
    }

    // MARK: Search

    public static func matches(_ name: String, _ query: String) -> Bool {
        name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Searches every subfolder of `root` by name, streaming results in batches.
    /// With `skipTopLevel`, items directly in `root` are left out (the caller already has them).
    public static func search(in root: URL, query: String, showHidden: Bool, skipTopLevel: Bool,
                              limit: Int = 5000) -> AsyncStream<[FileEntry]> {
        AsyncStream { continuation in
            let flag = CancelFlag()
            continuation.onTermination = { _ in flag.cancel() }
            DispatchQueue.global(qos: .userInitiated).async {
                var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
                if !showHidden { options.insert(.skipsHiddenFiles) }
                guard let walker = FileManager().enumerator(at: root, includingPropertiesForKeys: Array(entryKeys),
                                                            options: options, errorHandler: { _, _ in true }) else {
                    continuation.finish()
                    return
                }
                var batch: [FileEntry] = []
                var found = 0
                var lastFlush = Date()
                while let url = walker.nextObject() as? URL {
                    if flag.isCancelled { break }
                    guard matches(url.lastPathComponent, query) else { continue }
                    if skipTopLevel && walker.level == 1 { continue }
                    batch.append(entry(for: url))
                    found += 1
                    if found >= limit { break }
                    if batch.count >= 200 || Date().timeIntervalSince(lastFlush) > 0.2 {
                        continuation.yield(batch)
                        batch = []
                        lastFlush = Date()
                    }
                }
                if !batch.isEmpty { continuation.yield(batch) }
                continuation.finish()
            }
        }
    }

    public static func rename(_ url: URL, to newName: String, fm: FileManager = .default) throws -> URL {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FileOpError.emptyName }
        guard !name.contains("/"), !name.contains(":") else { throw FileOpError.invalidName }
        let old = url.lastPathComponent
        if name == old { return url.normalizedFileURL }
        let dir = url.deletingLastPathComponent()
        let dest = dir.appendingPathComponent(name)
        if name.lowercased() == old.lowercased() {
            // Case-only change: go through a temporary name so case-insensitive disks accept it.
            let tmp = dir.appendingPathComponent(".rename-\(UUID().uuidString)")
            try fm.moveItem(at: url, to: tmp)
            do { try fm.moveItem(at: tmp, to: dest) } catch {
                try? fm.moveItem(at: tmp, to: url)
                throw error
            }
            return dest.normalizedFileURL
        }
        if fm.fileExists(atPath: dest.path) { throw FileOpError.nameExists(name) }
        try fm.moveItem(at: url, to: dest)
        return dest.normalizedFileURL
    }

    public static func createFolder(in dir: URL, fm: FileManager = .default) throws -> URL {
        let url = uniqueURL(in: dir, baseName: "New folder", ext: "", fm: fm)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url.normalizedFileURL
    }

    public static func createTextFile(in dir: URL, fm: FileManager = .default) throws -> URL {
        let url = uniqueURL(in: dir, baseName: "New Text Document", ext: "txt", fm: fm)
        guard fm.createFile(atPath: url.path, contents: Data()) else {
            throw FileOpError.couldNotCreate(url.lastPathComponent)
        }
        return url.normalizedFileURL
    }

    public static func sizeInfo(of urls: [URL], fm: FileManager = FileManager()) -> SizeInfo {
        var info = SizeInfo()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
        for url in urls {
            let v = try? url.resourceValues(forKeys: keys)
            guard v?.isDirectory == true else {
                info.files += 1
                info.bytes += Int64(v?.fileSize ?? 0)
                continue
            }
            guard let walker = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                             errorHandler: { _, _ in true }) else { continue }
            for case let child as URL in walker {
                let cv = try? child.resourceValues(forKeys: keys)
                if cv?.isDirectory == true {
                    info.folders += 1
                } else {
                    info.files += 1
                    info.bytes += Int64(cv?.fileSize ?? 0)
                }
            }
        }
        return info
    }
}
