import Foundation

/// What dropping files on a folder does: move on the same disk, copy to another disk or with
/// Option, but only as far as the drag's source allows. Files dragged from an app that only
/// offers a copy (a mail attachment, an editor's project tree) are never moved out of it.
public enum DropRule {
    /// The drag operations that matter here (AppKit's NSDragOperation, without AppKit).
    public struct Operations: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let copy = Operations(rawValue: 1 << 0)
        public static let move = Operations(rawValue: 1 << 1)
        /// "Do what fits": the target decides.
        public static let generic = Operations(rawValue: 1 << 2)
    }

    /// The operation to show while dragging and what the drop will do; nil if it can't be dropped.
    public static func decide(sameVolume: Bool, forceCopy: Bool,
                              allowed: Operations) -> (shown: Operations, mode: TransferMode)? {
        let preferred: TransferMode = sameVolume && !forceCopy ? .move : .copy
        let want: Operations = preferred == .move ? .move : .copy
        if allowed.contains(want) { return (want, preferred) }
        if allowed.contains(.copy) { return (.copy, .copy) }
        if allowed.contains(.move) { return (.move, .move) }
        if allowed.contains(.generic) { return (.generic, preferred) }
        return nil
    }
}
