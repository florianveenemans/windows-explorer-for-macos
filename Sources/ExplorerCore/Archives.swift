import Foundation

public enum ArchiveError: LocalizedError {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

/// Compress to ZIP and extract archives, using the tools that ship with macOS
/// (zip, ditto, and bsdtar for tar/7z/rar).
public enum Archives {
    private static let suffixes = [".tar.gz", ".tar.bz2", ".tar.xz", ".zip", ".tar", ".tgz", ".tbz", ".tbz2", ".txz", ".7z", ".rar"]

    public static func isArchive(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return suffixes.contains { name.hasSuffix($0) && name.count > $0.count }
    }

    /// "photos.tar.gz" → "photos"
    public static func baseName(of archive: URL) -> String {
        let name = archive.lastPathComponent
        for suffix in suffixes where name.lowercased().hasSuffix(suffix) && name.count > suffix.count {
            return String(name.dropLast(suffix.count))
        }
        return archive.deletingPathExtension().lastPathComponent
    }

    /// Named after the first item, like Explorer: "report.txt" → "report.zip", "report (2).zip", ...
    public static func zipDestination(for urls: [URL], fm: FileManager = .default) -> URL {
        let first = urls[0]
        return FileOps.uniqueURL(in: first.deletingLastPathComponent(), baseName: FileOps.splitName(first).base,
                                 ext: "zip", fm: fm)
    }

    /// Zips the items (they may live in different folders; paths are kept relative to their common folder).
    public static func compress(_ urls: [URL], to destination: URL, progress: TransferProgress? = nil) throws {
        let parent = commonParent(urls)
        let relative = urls.map { url -> String in
            let path = url.normalizedFileURL.path
            let name = parent.path == "/" ? String(path.dropFirst()) : String(path.dropFirst(parent.path.count + 1))
            return name.hasPrefix("-") ? "./" + name : name // "-draft.txt" is a file, not a zip option
        }
        progress?.setTotal(nil)
        do {
            try run("/usr/bin/zip", ["-r", "-y", "-q", destination.path] + relative + ["-x", "*.DS_Store", "-x", "__MACOSX*"],
                    in: parent, progress: progress, measuring: destination)
        } catch {
            try? FileManager().removeItem(at: destination)
            throw error
        }
    }

    /// Extracts next to the archive. One item inside → it lands directly next to the archive;
    /// several → they go into a folder named after the archive. Returns what was created.
    public static func extract(_ archive: URL, progress: TransferProgress? = nil) throws -> URL {
        let fm = FileManager()
        let dir = archive.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".extracting-\(UUID().uuidString)")
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        progress?.setTotal(nil)

        if archive.pathExtension.lowercased() == "zip" {
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, temp.path], in: dir, progress: progress, measuring: temp)
        } else {
            try run("/usr/bin/tar", ["-xf", archive.path, "-C", temp.path], in: dir, progress: progress, measuring: temp)
        }

        try? fm.removeItem(at: temp.appendingPathComponent("__MACOSX"))
        let contents = try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != ".DS_Store" }
        if contents.count == 1, let only = contents.first {
            let (base, ext) = FileOps.splitName(only)
            let destination = FileOps.uniqueURL(in: dir, baseName: base, ext: ext, fm: fm)
            try fm.moveItem(at: only, to: destination)
            return destination.normalizedFileURL
        }
        let destination = FileOps.uniqueURL(in: dir, baseName: baseName(of: archive), ext: "", fm: fm)
        try fm.moveItem(at: temp, to: destination)
        return destination.normalizedFileURL
    }

    static func commonParent(_ urls: [URL]) -> URL {
        var parts = urls[0].normalizedFileURL.deletingLastPathComponent().pathComponents
        for url in urls.dropFirst() {
            let other = url.normalizedFileURL.deletingLastPathComponent().pathComponents
            var shared = 0
            while shared < min(parts.count, other.count) && parts[shared] == other[shared] { shared += 1 }
            parts = Array(parts.prefix(shared))
        }
        return URL(fileURLWithPath: NSString.path(withComponents: parts.isEmpty ? ["/"] : parts)).normalizedFileURL
    }

    /// Runs a tool, reporting how much it has written; pause suspends it, cancel stops it.
    private static func run(_ tool: String, _ args: [String], in dir: URL, progress: TransferProgress?, measuring output: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.currentDirectoryURL = dir
        // Errors go to a file: a pipe nobody reads while the tool runs fills up and stalls it.
        let errorLog = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: errorLog.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errorLog) }
        let errors = try FileHandle(forWritingTo: errorLog)
        defer { try? errors.close() }
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()

        var suspended = false
        var lastMeasure = Date.distantPast
        while process.isRunning {
            Thread.sleep(forTimeInterval: 0.1)
            guard let progress else { continue }
            if progress.isCancelled {
                if suspended { process.resume() }
                process.terminate()
                process.waitUntilExit()
                throw CancellationError()
            }
            if progress.isPaused != suspended {
                suspended = progress.isPaused
                _ = suspended ? process.suspend() : process.resume()
            }
            if Date().timeIntervalSince(lastMeasure) > 0.5 {
                lastMeasure = Date()
                progress.setDone(FileOps.sizeInfo(of: [output]).bytes)
            }
        }
        guard process.terminationStatus == 0 else {
            let message = ((try? String(contentsOf: errorLog, encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ArchiveError.failed(message.isEmpty ? "\(URL(fileURLWithPath: tool).lastPathComponent) failed." : message)
        }
    }
}
