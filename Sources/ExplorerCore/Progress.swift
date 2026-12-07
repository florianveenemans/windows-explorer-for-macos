import Darwin
import Foundation

/// Shared between a background file operation and the progress window.
/// The worker reports bytes and names; the window reads snapshots and sets pause/cancel.
public final class TransferProgress: @unchecked Sendable {
    public struct Snapshot: Equatable {
        public var totalBytes: Int64?
        public var doneBytes: Int64
        public var itemsDone: Int
        public var currentName: String
        public var isPaused: Bool
        public var isCancelled: Bool
    }

    private let lock = NSLock()
    private var total: Int64?
    private var committed: Int64 = 0   // finished items
    private var withinItem: Int64 = 0  // finished files inside the current folder
    private var current: Int64 = 0     // bytes of the file being copied right now
    private var items = 0
    private var name = ""
    private var paused = false
    private var cancelled = false

    public init() {}

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    public var snapshot: Snapshot {
        locked {
            Snapshot(totalBytes: total, doneBytes: committed + withinItem + current, itemsDone: items,
                     currentName: name, isPaused: paused, isCancelled: cancelled)
        }
    }

    public var isCancelled: Bool { locked { cancelled } }
    public var isPaused: Bool { locked { paused } }

    public func cancel() { locked { cancelled = true } }
    public func setPaused(_ on: Bool) { locked { paused = on } }
    public func setTotal(_ bytes: Int64?) { locked { total = bytes } }
    public func setCurrent(_ itemName: String) { locked { name = itemName } }
    public func fileProgress(_ bytes: Int64) { locked { current = bytes } }

    public func fileFinished(_ bytes: Int64) {
        locked {
            withinItem += bytes
            current = 0
        }
    }

    /// An item (file or whole folder) is done; its full size counts, whatever the callbacks said.
    public func itemFinished(bytes: Int64) {
        locked {
            committed += bytes
            withinItem = 0
            current = 0
            items += 1
        }
    }

    /// For tools that only report a running total (zip / unzip).
    public func setDone(_ bytes: Int64) { locked { committed = bytes } }

    /// Blocks while paused. Returns true when the operation was cancelled.
    public func waitWhilePaused() -> Bool {
        while true {
            let (p, c) = locked { (paused, cancelled) }
            if c { return true }
            if !p { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}

extension FileOps {
    /// Copies a file or folder with the system copy engine (keeps all metadata, clones on APFS),
    /// reporting progress and honouring pause/cancel. A cancelled copy leaves nothing behind.
    static func copyWithProgress(_ source: URL, to destination: URL, progress: TransferProgress) throws {
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }

        let context = Unmanaged.passUnretained(progress).toOpaque()
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context)
        let callback: copyfile_callback_t = { what, stage, state, src, _, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let progress = Unmanaged<TransferProgress>.fromOpaque(ctx).takeUnretainedValue()
            if progress.waitWhilePaused() { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                progress.fileProgress(Int64(copied))
            } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH, let src {
                var info = stat()
                if lstat(src, &info) == 0 { progress.fileFinished(Int64(info.st_size)) }
            } else if what == COPYFILE_RECURSE_ERROR || stage == COPYFILE_ERR {
                return COPYFILE_QUIT
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))

        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_CLONE)
        let status = copyfile(source.path, destination.path, state, flags)
        let code = errno
        if status != 0 {
            try? FileManager().removeItem(at: destination) // never leave a half-copied item
            if progress.isCancelled { throw CancellationError() }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code == 0 ? EIO : code))
        }
    }
}
