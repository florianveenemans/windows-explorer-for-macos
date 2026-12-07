import Foundation

/// One file change that already happened.
public enum UndoStep: Equatable {
    /// An item was moved or renamed (also: moved to the Trash).
    case moved(from: URL, to: URL)
    /// A new item was made (a copy, a new folder). Undo moves it to the Trash.
    case created(URL)
}

public struct UndoGroup: Equatable {
    public let title: String
    public let steps: [UndoStep]

    public init(title: String, steps: [UndoStep]) {
        self.title = title
        self.steps = steps
    }
}

/// Explorer-style undo/redo for file operations. Nothing is ever deleted for good:
/// undoing a copy or a new folder moves it to the Trash, and redo brings it back.
public final class UndoHistory {
    public private(set) var undoStack: [UndoGroup] = []
    public private(set) var redoStack: [UndoGroup] = []
    public var limit = 100

    private let fm: FileManager
    private let trasher: (URL) throws -> URL

    public init(fm: FileManager = .default, trasher: ((URL) throws -> URL)? = nil) {
        self.fm = fm
        self.trasher = trasher ?? { try FileOps.moveToTrash($0, fm: fm) }
    }

    public func record(_ group: UndoGroup) {
        guard !group.steps.isEmpty else { return }
        undoStack.append(group)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }

    /// Reverts the last group. Returns it plus the items that are back in place.
    /// If a step fails, what was already reverted can be redone and the rest can still be undone.
    public func undo() throws -> (group: UndoGroup, restored: [URL])? {
        guard let group = undoStack.popLast() else { return nil }
        var redo: [UndoStep] = []
        var restored: [URL] = []
        var remaining = group.steps
        do {
            while let step = remaining.last {
                switch step {
                case .moved(let from, let to):
                    try FileOps.move(to, to: from, fm: fm)
                    redo.insert(step, at: 0)
                    restored.append(from)
                case .created(let url):
                    let trashed = try trasher(url)
                    redo.insert(.moved(from: trashed, to: url), at: 0)
                }
                remaining.removeLast()
            }
        } catch {
            if !redo.isEmpty { redoStack.append(UndoGroup(title: group.title, steps: redo)) }
            undoStack.append(UndoGroup(title: group.title, steps: remaining))
            throw error
        }
        redoStack.append(UndoGroup(title: group.title, steps: redo))
        return (group, restored)
    }

    /// Does the last undone group again. Returns it plus the items it put in place.
    /// If a step fails, what was already redone can be undone and the rest can still be redone.
    public func redo() throws -> (group: UndoGroup, restored: [URL])? {
        guard let group = redoStack.popLast() else { return nil }
        var restored: [URL] = []
        var done: [UndoStep] = []
        for (index, step) in group.steps.enumerated() {
            do {
                if case .moved(let from, let to) = step {
                    try FileOps.move(from, to: to, fm: fm)
                    restored.append(to)
                }
                done.append(step)
            } catch {
                redoStack.append(UndoGroup(title: group.title, steps: Array(group.steps[index...])))
                if !done.isEmpty { undoStack.append(UndoGroup(title: group.title, steps: done)) }
                throw error
            }
        }
        undoStack.append(group)
        return (group, restored)
    }
}

/// Thread-safe stop signal for background work.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
