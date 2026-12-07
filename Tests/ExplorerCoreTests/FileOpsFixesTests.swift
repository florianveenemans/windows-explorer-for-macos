import XCTest
@testable import ExplorerCore

/// Edge cases: nested selections, failed replaces, partial undo, symlinks, odd archive names.
extension FileOpsTests {
    // MARK: Nested selections (search results hold a folder and its own files)

    func testTrashSkipsItemsInsideSelectedFolder() {
        let f = folder("f")
        let inner = file("f/a.txt")
        let result = FileOps.trash([f, inner], trasher: fakeTrash)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.steps.count, 1)
        XCTAssertFalse(exists("f"))
    }

    func testPlanSkipsItemsInsideSelectedFolder() throws {
        let f = folder("f")
        let inner = file("f/a.txt")
        let to = folder("to")
        let plan = try FileOps.plan(sources: [inner, f], into: to, mode: .copy) { _ in .skip }
        XCTAssertEqual(names(plan), ["f"])
    }

    func testTopLevelKeepsSiblingsWithSimilarNames() {
        let a = root.appendingPathComponent("a")
        let ab = root.appendingPathComponent("ab/x.txt")
        XCTAssertEqual(FileOps.topLevel([a, ab, a]).count, 2)
    }

    // MARK: Replace that fails

    func testFailedReplacePutsTheOriginalBack() throws {
        let src = file("a.txt", "new")
        folder("to")
        file("to/a.txt", "old")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: src.path) // the copy will fail
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: src.path) }

        let plan = try FileOps.plan(sources: [src], into: root.appendingPathComponent("to"), mode: .copy) { _ in .replace }
        let result = FileOps.execute(plan, mode: .copy, trasher: fakeTrash)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(text("to/a.txt"), "old")
        XCTAssertTrue(result.steps.isEmpty, "nothing left to undo")
    }

    // MARK: Undo that fails halfway

    func testUndoFailingHalfwayKeepsTheRestUndoable() throws {
        let history = UndoHistory(trasher: fakeTrash)
        let x1 = file("x1.txt"), x2 = file("x2.txt")
        let t1 = try fakeTrash(x1), t2 = try fakeTrash(x2)
        history.record(UndoGroup(title: "Delete", steps: [.moved(from: x1.normalizedFileURL, to: t1),
                                                          .moved(from: x2.normalizedFileURL, to: t2)]))
        file("x1.txt", "someone else's") // blocks putting x1 back

        XCTAssertThrowsError(try history.undo())
        XCTAssertTrue(exists("x2.txt"))
        XCTAssertEqual(history.undoStack.last?.steps, [.moved(from: x1.normalizedFileURL, to: t1)])
        XCTAssertEqual(history.redoStack.last?.steps, [.moved(from: x2.normalizedFileURL, to: t2)])

        // Once the name is free again, the rest can be undone.
        try fm.removeItem(at: root.appendingPathComponent("x1.txt"))
        _ = try history.undo()
        XCTAssertTrue(exists("x1.txt"))
    }

    func testRedoFailingHalfwayKeepsTheRestRedoable() throws {
        let history = UndoHistory(trasher: fakeTrash)
        let a = file("a.txt"), b = file("b.txt")
        folder("to")
        let a2 = root.appendingPathComponent("to/a.txt").normalizedFileURL
        let b2 = root.appendingPathComponent("to/b.txt").normalizedFileURL
        try fm.moveItem(at: a, to: a2)
        try fm.moveItem(at: b, to: b2)
        history.record(UndoGroup(title: "Move", steps: [.moved(from: a.normalizedFileURL, to: a2),
                                                        .moved(from: b.normalizedFileURL, to: b2)]))
        _ = try history.undo()
        file("to/b.txt", "blocker") // b can't go back to "to"

        XCTAssertThrowsError(try history.redo())
        XCTAssertTrue(exists("to/a.txt"))
        XCTAssertEqual(history.redoStack.last?.steps, [.moved(from: b.normalizedFileURL, to: b2)])
        XCTAssertEqual(history.undoStack.last?.steps, [.moved(from: a.normalizedFileURL, to: a2)])
    }

    // MARK: Symlinks

    func testSymlinkCanBeCopiedIntoTheFolderItPointsTo() throws {
        let target = folder("target")
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let plan = try FileOps.plan(sources: [link], into: target, mode: .copy) { _ in .skip }
        XCTAssertEqual(names(plan), ["link"])
    }

    func testDanglingSymlinkCanBeMoved() throws {
        let link = root.appendingPathComponent("dangling")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: root.appendingPathComponent("gone").path)
        let to = folder("to")
        let plan = try FileOps.plan(sources: [link], into: to, mode: .move) { _ in .skip }
        let result = FileOps.execute(plan, mode: .move)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: to.appendingPathComponent("dangling").path))
    }

    func testFolderStillCantGoIntoItself() {
        let f = folder("f")
        let sub = folder("f/sub")
        XCTAssertThrowsError(try FileOps.plan(sources: [f], into: sub, mode: .move) { _ in .skip })
    }

    // MARK: Archives

    func testZipNameStartingWithDash() throws {
        let draft = file("-draft.txt", "x")
        let zip = root.appendingPathComponent("out.zip")
        try Archives.compress([draft], to: zip)
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        list.arguments = ["-Z1", zip.path]
        let out = Pipe()
        list.standardOutput = out
        try list.run()
        list.waitUntilExit()
        let names = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(names.trimmingCharacters(in: .whitespacesAndNewlines), "-draft.txt")
    }
}
