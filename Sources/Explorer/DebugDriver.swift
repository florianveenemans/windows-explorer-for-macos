import AppKit

/// Test hook, off unless EXPLORER_DEBUG_SCRIPT points at a script file.
/// Lets the app replay keys/clicks and snapshot its own window, so the UI can be checked
/// without screen-recording permission. One step per line:
///   wait <seconds> | snap <file.png> | key <keyCode> [cmd ctrl opt shift] | type <text>
///   click <x> <y> | dclick <x> <y> | dump        (x/y in points from the window's top-left)
///   dragrow <row> <dx> <dy> | dragicon <name> <dx> <dy> | dragpb | probegrid <name> | probedrag
///   assertdrag <label> <name,name> | dragstatus | fileschanged
///   (a scripted drag starts a real drag session, so dragpb shows what other apps would get,
///   but the drop itself never lands: the window server follows the real mouse)
enum DebugDriver {
    static weak var model: WindowModel?
    static private(set) var isRunning = false
    private static var pendingChoice: String?

    static func startIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["EXPLORER_DEBUG_SCRIPT"],
              let script = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        isRunning = true
        // Log every menu that opens (right-click menus), then close it so the script can go on.
        let logURL = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("debug-log.txt")
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
            append(logURL, "menu: " + menu.items.map { $0.isSeparatorItem ? "|" : $0.title }.joined(separator: ", "))
            let choice = pendingChoice.flatMap { title in menu.items.firstIndex { $0.title == title } }
            pendingChoice = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                menu.cancelTracking()
                if let choice { menu.performActionForItem(at: choice) }
            }
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
        let steps = script.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }
        run(steps[...], dir: dir, log: dir.appendingPathComponent("debug-log.txt"))
    }

    private static func run(_ steps: ArraySlice<[String]>, dir: URL, log: URL) {
        guard let step = steps.first else { NSApp.terminate(nil); return }
        let rest = steps.dropFirst()
        let arg = step.count > 1 ? step[1] : ""
        var delay = 0.4
        let window = NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.className.contains("Window") && $0.title != "File operations" }
        if let window, !window.isKeyWindow, window.attachedSheet == nil {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        switch step[0] {
        case "wait": delay = Double(arg) ?? 1
        case "snap": if let window { snap(window, to: dir.appendingPathComponent(arg)) }
        case "snapops":
            if let ops = NSApp.windows.first(where: { $0.title == "File operations" && $0.isVisible }) {
                snap(ops, to: dir.appendingPathComponent(arg))
            } else {
                append(log, "no operations window")
            }
        case "dump": append(log, dump(window))
        case "key":
            let parts = arg.split(separator: " ").map(String.init)
            if let window, let code = UInt16(parts[0]) { postKey(code, chars: "", mods: flags(parts.dropFirst()), window) }
        case "type":
            if let window { for ch in arg { postKey(0, chars: String(ch), mods: [], window) } }
        case "click", "dclick":
            let parts = arg.split(separator: " ").map(String.init)
            let xy = parts.prefix(2).compactMap { Double($0) }
            if let window, xy.count == 2 {
                click(window, x: xy[0], y: xy[1], double: step[0] == "dclick", mods: flags(parts.dropFirst(2)))
            }
        case "cancelop":
            OperationCenter.shared.operations.first?.cancel()
        case "pauseop":
            OperationCenter.shared.operations.first?.togglePause()
        case "choose":
            pendingChoice = arg
        case "rclick":
            let xy = arg.split(separator: " ").compactMap { Double($0) }
            if let window, xy.count == 2 { rightClick(window, x: xy[0], y: xy[1]) }
        case "drag":
            let v = arg.split(separator: " ").compactMap { Double($0) }
            if let window, v.count == 4 { drag(window, from: (v[0], v[1]), to: (v[2], v[3])) }
        case "home":
            model?.active.showHome()
        case "clickrow":
            // Clicks the middle of a row in the details list (arg: row index).
            func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
            if let window, let content = window.contentView, let table = tables(content).first {
                let r = table.convert(table.rect(ofRow: Int(arg) ?? 0), to: nil)
                click(window, x: r.midX, y: window.frame.height - r.midY, double: false)
            }
        case "probedrag":
            if let window { append(log, probeDrag(window)) }
        case "dragrow":
            // Drags row <n> of the details list by <dx> <dy> points.
            func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
            let v = arg.split(separator: " ").compactMap { Double($0) }
            if let window, v.count == 3, let content = window.contentView, let table = tables(content).first {
                let r = table.convert(table.rect(ofRow: Int(v[0])), to: nil)
                let x = r.minX + 60, y = window.frame.height - r.midY
                drag(window, from: (x, y), to: (x + v[1], y + v[2]))
            }
        case "dragicon":
            // Drags the icon named <name> by <dx> <dy> in the icon views.
            func grids(_ v: NSView) -> [GridMouseView] { (v as? GridMouseView).map { [$0] } ?? v.subviews.flatMap(grids) }
            let parts = arg.split(separator: " ").map(String.init)
            if let window, parts.count == 3, let content = window.contentView, let grid = grids(content).first,
               let frame = grid.frames.frames.first(where: { $0.key.lastPathComponent == parts[0] })?.value,
               let dx = Double(parts[1]), let dy = Double(parts[2]) {
                let p = grid.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
                let x = p.x, y = window.frame.height - p.y
                drag(window, from: (x, y), to: (x + dx, y + dy))
            } else {
                append(log, "dragicon: not found")
            }
        case "probegrid":
            // First-click handling of the icon views on icon <name> and on empty space.
            func grids(_ v: NSView) -> [GridMouseView] { (v as? GridMouseView).map { [$0] } ?? v.subviews.flatMap(grids) }
            if let window, let content = window.contentView, let grid = grids(content).first {
                func event(_ p: NSPoint, _ mods: NSEvent.ModifierFlags = []) -> NSEvent? {
                    NSEvent.mouseEvent(with: .leftMouseDown, location: grid.convert(p, to: nil), modifierFlags: mods,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                var out = "probegrid:"
                if let f = grid.frames.frames.first(where: { $0.key.lastPathComponent == arg })?.value, let e = event(NSPoint(x: f.midX, y: f.midY)) {
                    out += " item firstMouse=\(grid.acceptsFirstMouse(for: e)) delay=\(grid.shouldDelayWindowOrdering(for: e))"
                    if let c = event(NSPoint(x: f.midX, y: f.midY), .control) { out += " ctrl firstMouse=\(grid.acceptsFirstMouse(for: c))" }
                }
                if let e = event(NSPoint(x: grid.bounds.maxX - 5, y: grid.bounds.maxY - 5)) {
                    out += " empty firstMouse=\(grid.acceptsFirstMouse(for: e)) delay=\(grid.shouldDelayWindowOrdering(for: e))"
                }
                append(log, out)
            }
        case "fileschanged":
            NotificationCenter.default.post(name: .explorerFilesChanged, object: nil)
        case "assertdrag":
            // assertdrag <label> <name,name,...>: the last drag carries exactly these files, as file URLs
            // and as the legacy filename list (what Cocoa, Electron/Chrome, Adobe, Java... apps read).
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            let label = parts.first ?? "?"
            let want = (parts.count > 1 ? parts[1] : "").split(separator: ",").map(String.init).sorted()
            let pb = NSPasteboard(name: .drag)
            let fileURLs = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }
            let urlNames = fileURLs.map { $0.standardizedFileURL.lastPathComponent }.sorted()
            let legacy = ((pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String]) ?? [])
                .map { ($0 as NSString).lastPathComponent }.sorted()
            let ok = urlNames == want && legacy == want && (pb.pasteboardItems?.count ?? 0) == want.count
            append(log, "\(ok ? "PASS" : "FAIL") \(label): want \(want) fileURLs \(urlNames) filenames \(legacy) items \(pb.pasteboardItems?.count ?? 0)")
        case "dragstatus":
            func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
            if let window, let content = window.contentView, let table = tables(content).first {
                append(log, "dragstatus: mode=\(RowDragHooks.mode) \(RowDragHooks.status(table))")
            }
        case "dragpb":
            // What the last drag put on the drag pasteboard, per item.
            let pb = NSPasteboard(name: .drag)
            let items = (pb.pasteboardItems ?? []).enumerated().map { i, item in
                "  item\(i): " + item.types.map { "\($0.rawValue)=\(item.string(forType: $0)?.prefix(90) ?? "<data \(item.data(forType: $0)?.count ?? -1)>")" }.joined(separator: " | ")
            }
            append(log, "dragpb change=\(pb.changeCount) items=\(items.count)\n" + items.joined(separator: "\n"))
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { run(rest, dir: dir, log: log) }
    }

    private static func flags(_ names: ArraySlice<String>) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        for n in names {
            switch n {
            case "cmd": f.insert(.command)
            case "ctrl": f.insert(.control)
            case "opt": f.insert(.option)
            case "shift": f.insert(.shift)
            default: break
            }
        }
        return f
    }

    private static func postKey(_ code: UInt16, chars: String, mods: NSEvent.ModifierFlags, _ window: NSWindow) {
        let special: [UInt16: String] = [36: "\r", 51: "\u{7f}", 53: "\u{1b}", 120: "\u{F705}", 96: "\u{F708}",
                                         123: "\u{F702}", 124: "\u{F703}", 125: "\u{F701}", 126: "\u{F700}"]
        let letters: [UInt16: String] = [0: "a", 8: "c", 9: "v", 7: "x", 37: "l", 3: "f", 45: "n", 34: "i", 2: "d",
                                         17: "t", 13: "w", 6: "z", 16: "y", 35: "p", 48: "\t",
                                         18: "1", 19: "2", 20: "3", 21: "4", 22: "6"]
        let c = chars.isEmpty ? (special[code] ?? letters[code] ?? "") : chars
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: c,
                                        charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    private static func rightClick(_ window: NSWindow, x: Double, y: Double) {
        let point = NSPoint(x: x, y: window.frame.height - y)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    private static func drag(_ window: NSWindow, from: (Double, Double), to: (Double, Double)) {
        let steps = 8
        for i in 0...(steps + 1) {
            let t = min(Double(i) / Double(steps), 1)
            let point = NSPoint(x: from.0 + (to.0 - from.0) * t, y: window.frame.height - (from.1 + (to.1 - from.1) * t))
            let type: NSEvent.EventType = i == 0 ? .leftMouseDown : (i == steps + 1 ? .leftMouseUp : .leftMouseDragged)
            if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    private static func click(_ window: NSWindow, x: Double, y: Double, double: Bool, mods: NSEvent.ModifierFlags = []) {
        let point = NSPoint(x: x, y: window.frame.height - y)
        for count in (double ? [1, 2] : [1]) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        }
    }

    private static func snap(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func dump(_ window: NSWindow?) -> String {
        guard let m = model else { return "no window" }
        let s = m.active
        let responder = window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
        return """
        current=\(s.current.path) selection=\(s.selection.map(\.lastPathComponent).sorted()) renaming=\(s.renaming?.lastPathComponent ?? "-") \
        ops=\(OperationCenter.shared.operations.map { "\($0.verb) \($0.fraction.map { "\(Int($0 * 100))%" } ?? "?") paused=\($0.snapshot.isPaused) speed=\(Int($0.bytesPerSecond / 1_000_000))MB/s" }) \
        home=\(s.isHomePage) recentFiles=\(RecentFiles.shared.items.count) \
        closeButton=\(NSApp.windows.first { $0.isVisible }?.standardWindowButton(.closeButton).map { !$0.isHidden && $0.superview != nil } ?? false) \
        focused=\(s.listFocused) view=\(s.viewMode.rawValue) tabs=\(m.tabs.map(\.current.lastPathComponent))@\(m.activeIndex) \
        preview=\(m.showPreview) undo=\(UndoCenter.shared.undoTitle ?? "-")/\(UndoCenter.shared.redoTitle ?? "-") \
        searching=\(s.isSearching) editingAddress=\(s.isEditingAddress) search=\(s.searchText) status=\(s.statusMessage ?? "-") \
        back=\(s.backStack.count) responder=\(responder) recent=\(QuickAccess.shared.recent.prefix(3).map(\.lastPathComponent)) \
        pinned=\(QuickAccess.shared.pinned.map(\.lastPathComponent)) visible=\(s.visibleEntries.map(\.name))
        """
    }

    /// What the details list hands to another app when a row is dragged out.
    private static func probeDrag(_ window: NSWindow) -> String {
        func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
        guard let content = window.contentView, let table = tables(content).first else { return "probedrag: no table" }
        typealias MaskFn = @convention(c) (AnyObject, Selector, AnyObject?, Int) -> UInt
        let sel = NSSelectorFromString("draggingSession:sourceOperationMaskForDraggingContext:")
        var masks = "?"
        if let method = class_getInstanceMethod(type(of: table), sel) {
            let fn = unsafeBitCast(method_getImplementation(method), to: MaskFn.self)
            masks = "outside=\(fn(table, sel, nil, NSDraggingContext.outsideApplication.rawValue)) inside=\(fn(table, sel, nil, NSDraggingContext.withinApplication.rawValue))"
        }
        var out = "probedrag: table \(type(of: table)) mask \(masks)"
        out += " ds=\(table.dataSource.map { String(describing: type(of: $0)) } ?? "nil") dl=\(table.delegate.map { String(describing: type(of: $0)) } ?? "nil")"
        out += " dsResponds=\((table.dataSource as AnyObject?)?.responds(to: #selector(NSTableViewDataSource.tableView(_:pasteboardWriterForRow:))) ?? false)"
        var writer = table.dataSource?.tableView?(table, pasteboardWriterForRow: 0)
        if writer == nil, let ov = table as? NSOutlineView, let item = ov.item(atRow: 0) {
            writer = ov.dataSource?.outlineView?(ov, pasteboardWriterForItem: item)
            out += " (outline)"
        }
        out += " writer=\(writer.map { String(describing: type(of: $0)) } ?? "nil")"
        if let writer {
            let pb = NSPasteboard(name: NSPasteboard.Name("explorer-probe"))
            pb.clearContents()
            pb.writeObjects([writer])
            out += " types=\(pb.types?.map(\.rawValue) ?? [])"
            out += " filenames=\(String(describing: pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))))"
            out += " fileURL=\(pb.string(forType: .fileURL) ?? "nil")"
        }
        return out
    }

    private static func append(_ url: URL, _ line: String) {
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }
}
