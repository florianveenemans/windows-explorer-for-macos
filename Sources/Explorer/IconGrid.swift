import AppKit
import ExplorerCore
import QuickLookThumbnailing
import SwiftUI

/// Picture thumbnails (images, PDFs, videos...) with the file icon as fallback.
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for entry: FileEntry, size: CGFloat) async -> NSImage? {
        let key = "\(entry.url.path)|\(entry.modified.timeIntervalSince1970)|\(Int(size))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: entry.url, size: CGSize(width: size, height: size),
                                                   scale: scale, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = rep.nsImage
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Where each visible icon is, in the grid's coordinates. A plain class so updates don't redraw.
final class GridFrames {
    var frames: [URL: CGRect] = [:]
}

private struct ItemFrameKey: PreferenceKey {
    static let defaultValue: [URL: CGRect] = [:]
    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Large / medium icons view.
struct IconGrid: View {
    @Bindable var state: BrowserState
    private var clipboard = Clipboard.shared
    @FocusState private var focused: Bool
    @State private var frames = GridFrames()

    init(state: BrowserState) { self.state = state }

    var body: some View {
        let rows = state.visibleEntries
        let size = state.viewMode.iconSize
        let cellWidth = size + 44
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth, maximum: cellWidth), spacing: 6, alignment: .top)],
                              alignment: .leading, spacing: 6) {
                        ForEach(rows) { entry in
                            IconCell(entry: entry, state: state, size: size, width: cellWidth,
                                     isSelected: state.selection.contains(entry.url),
                                     isCut: clipboard.cutURLs.contains(entry.url),
                                     isDropTarget: state.dropTarget == entry.url)
                                .id(entry.url)
                                .background(GeometryReader { cell in
                                    Color.clear.preference(key: ItemFrameKey.self, value: [entry.url: cell.frame(in: .named("grid"))])
                                })
                                .contextMenu {
                                    ItemMenu(urls: state.selection.contains(entry.url) ? state.selectedURLs : [entry.url], state: state)
                                }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .contextMenu { BackgroundMenu(state: state) }
                    .coordinateSpace(.named("grid"))
                    .onPreferenceChange(ItemFrameKey.self) { frames.frames = $0 }
                    // Clicks, box selection, dragging and dropping are handled by one AppKit layer.
                    .overlay(GridMouseLayer(state: state, frames: frames))
                }
                .onChange(of: state.selectionAnchor) { _, anchor in
                    if let anchor { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(anchor) } }
                }
            }
            .onAppear { state.gridColumns = columns(width: geo.size.width, cell: cellWidth) }
            .onChange(of: geo.size.width) { _, width in state.gridColumns = columns(width: width, cell: cellWidth) }
            .onChange(of: state.viewMode) { state.gridColumns = columns(width: geo.size.width, cell: state.viewMode.iconSize + 44) }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .overlay {
            if rows.isEmpty {
                Text(state.isSearchActive ? (state.isSearching ? "Searching…" : "No items match your search.") : "This folder is empty.")
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: focused) { _, isFocused in state.listFocused = isFocused }
        .onChange(of: state.listFocusRequest) { focused = true }
        // A search typed on Home opens this list: the search box keeps the focus.
        .onAppear { if !state.isSearchActive { focused = true } }
    }

    private func columns(width: CGFloat, cell: CGFloat) -> Int {
        max(1, Int((width - 24 + 6) / (cell + 6)))
    }
}

private struct IconCell: View {
    let entry: FileEntry
    let state: BrowserState
    let size: CGFloat
    let width: CGFloat
    let isSelected: Bool
    let isCut: Bool
    let isDropTarget: Bool
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                } else {
                    Image(nsImage: IconCache.icon(for: entry.url, size: size))
                        .resizable()
                }
            }
            .frame(width: size, height: size)

            if state.renaming == entry.url {
                RenameField(entry: entry, state: state)
                    .font(.system(size: 11))
            } else {
                Text(entry.name)
                    .font(.system(size: 11))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 3).fill(isSelected ? Color.accentColor : .clear)
                    )
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
            }
        }
        .padding(.vertical, 6)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(isSelected || isDropTarget ? Color.accentColor.opacity(0.18) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: isDropTarget ? 2 : 0)
        )
        .opacity(isCut || entry.isHidden ? 0.5 : 1)
        .task(id: "\(entry.url.path)|\(entry.modified.timeIntervalSince1970)|\(size)") {
            guard !entry.isFolder else { return }
            thumbnail = await Thumbnails.image(for: entry, size: size)
        }
    }
}

// MARK: Mouse layer

struct GridMouseLayer: NSViewRepresentable {
    let state: BrowserState
    let frames: GridFrames

    func makeNSView(context: Context) -> GridMouseView {
        let view = GridMouseView()
        view.registerForDraggedTypes([.fileURL])
        view.state = state
        view.frames = frames
        return view
    }

    func updateNSView(_ view: GridMouseView, context: Context) {
        view.state = state
        view.frames = frames
    }
}

/// Sits on top of the icons and does what Explorer does with the mouse:
/// click / ⌘-click / Shift-click, double-click to open, drag on empty space for a selection box,
/// drag icons to move the whole selection, and drop onto folders.
final class GridMouseView: NSView, NSDraggingSource {
    weak var state: BrowserState?
    var frames = GridFrames()

    private var downItem: URL?
    private var downPoint = NSPoint.zero
    private var isDragging = false
    private var deferredSelect: URL?
    private var boxOrigin: NSPoint?
    private var boxBase: Set<URL> = []
    private var box: NSRect? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    /// Right-clicks, scrolling and gestures go to the SwiftUI views underneath (context menus, scrolling).
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent {
            let passThrough: Set<NSEvent.EventType> = [.rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown,
                                                       .otherMouseUp, .otherMouseDragged, .scrollWheel, .magnify,
                                                       .smartMagnify, .swipe, .rotate, .beginGesture, .endGesture]
            if passThrough.contains(event.type) { return nil }
            if event.type == .leftMouseDown && event.modifierFlags.contains(.control) { return nil } // ctrl-click = right-click
        }
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        if let renaming = state?.renaming, frames.frames[renaming]?.contains(local) == true { return nil } // let the text field have it
        return super.hitTest(point)
    }

    private func item(at point: NSPoint) -> URL? {
        frames.frames.first { $0.value.contains(point) }?.key
    }

    /// A press on an icon in a window that isn't in front counts right away (select, start a drag),
    /// and the window stays where it is until the mouse is released, like Finder. Without this the
    /// first press only brought Explorer forward, over the window the file was meant to go to.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { pressesItem(event) }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { pressesItem(event) }

    private func pressesItem(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseDown, !event.modifierFlags.contains(.control) else { return false }
        return item(at: convert(event.locationInWindow, from: nil)) != nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let state else { return }
        let point = convert(event.locationInWindow, from: nil)
        if state.renaming != nil { window?.makeFirstResponder(nil) } // finishes the rename
        state.listFocusRequest += 1
        isDragging = false
        deferredSelect = nil
        downPoint = point
        downItem = item(at: point)
        let flags = event.modifierFlags

        if let hit = downItem {
            if event.clickCount >= 2 {
                downItem = nil
                state.open([hit])
                return
            }
            if flags.contains(.command) || flags.contains(.shift) {
                state.select(hit, modifiers: flags)
            } else if state.selection.contains(hit) {
                deferredSelect = hit // keep the selection in case this becomes a drag
                state.selectionAnchor = hit
            } else {
                state.select(hit, modifiers: [])
            }
        } else {
            boxOrigin = point
            boxBase = flags.contains(.command) || flags.contains(.shift) ? state.selection : []
            state.selection = boxBase
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let state else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let item = downItem, !isDragging {
            guard hypot(point.x - downPoint.x, point.y - downPoint.y) > 4 else { return }
            isDragging = true
            deferredSelect = nil
            if !state.selection.contains(item) { state.selection = [item] }
            startDrag(state.selectedURLs, event: event, at: point)
        } else if let origin = boxOrigin {
            let rect = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                              width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            box = rect
            let inside = frames.frames.filter { $0.value.intersects(rect) }.map(\.key)
            state.selection = boxBase.union(inside)
            autoscroll(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let item = deferredSelect, !isDragging { state?.select(item, modifiers: []) }
        deferredSelect = nil
        downItem = nil
        boxOrigin = nil
        box = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let box else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
        box.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.7).setStroke()
        let outline = NSBezierPath(rect: box.insetBy(dx: 0.5, dy: 0.5))
        outline.lineWidth = 1
        outline.stroke()
    }

    // MARK: Dragging out (all selected items)

    private func startDrag(_ urls: [URL], event: NSEvent, at point: NSPoint) {
        let items: [NSDraggingItem] = urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = IconCache.icon(for: url, size: 64)
            let frame = frames.frames[url]
                ?? NSRect(x: point.x - 32 + CGFloat(index * 6), y: point.y - 32 + CGFloat(index * 6), width: 64, height: 64)
            item.setDraggingFrame(NSRect(x: frame.midX - 32, y: frame.minY + 6, width: 64, height: 64), contents: icon)
            return item
        }
        NSApp.preventWindowOrdering() // a background window stays behind the app the files go to
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy] : [.copy, .move, .link, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        state?.reload()
    }

    // MARK: Dropping in (onto a folder icon, or into this folder)

    private func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .map(\.normalizedFileURL)
    }

    private func folderTarget(_ info: NSDraggingInfo, dragged: [URL]) -> URL? {
        guard let state, let hit = item(at: convert(info.draggingLocation, from: nil)), !dragged.contains(hit),
              state.visibleEntries.first(where: { $0.url == hit })?.isFolder == true else { return nil }
        return hit
    }

    private struct DropPlan {
        let urls: [URL]
        let target: URL
        let operation: NSDragOperation
        let mode: TransferMode
    }

    /// Move on the same disk, copy to another disk or with Option, but only as far as the source
    /// allows: files from an app that only offers a copy are never moved out of it.
    private func dropPlan(_ info: NSDraggingInfo) -> DropPlan? {
        guard let state, !state.isHomePage else { return nil }
        let dragged = draggedURLs(info)
        guard !dragged.isEmpty else { return nil }
        let dir = folderTarget(info, dragged: dragged) ?? state.current
        let option = NSEvent.modifierFlags.contains(.option)
        if !option && dragged.allSatisfy({ $0.deletingLastPathComponent().normalizedFileURL == dir }) { return nil } // already here
        let mask = info.draggingSourceOperationMask
        var allowed: DropRule.Operations = []
        if mask.contains(.copy) { allowed.insert(.copy) }
        if mask.contains(.move) { allowed.insert(.move) }
        if mask.contains(.generic) { allowed.insert(.generic) }
        guard let decision = DropRule.decide(sameVolume: dragged.allSatisfy { FileOps.sameVolume($0, dir) },
                                             forceCopy: option, allowed: allowed) else { return nil }
        let operation: NSDragOperation = decision.shown == .copy ? .copy : decision.shown == .move ? .move : .generic
        return DropPlan(urls: dragged, target: dir, operation: operation, mode: decision.mode)
    }

    private func dropOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        let plan = dropPlan(info)
        state?.dropTarget = plan?.target == state?.current ? nil : plan?.target
        return plan?.operation ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropOperation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { state?.dropTarget = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { state?.dropTarget = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let state else { return false }
        state.dropTarget = nil
        guard let plan = dropPlan(sender) else { return false }
        // Run after the drag finishes, so a "replace or skip" question doesn't block the drag.
        // The mode is fixed now: letting go of Option right after the drop must not turn a copy into a move.
        DispatchQueue.main.async { _ = state.drop(plan.urls, into: plan.target, mode: plan.mode) }
        return true
    }
}
