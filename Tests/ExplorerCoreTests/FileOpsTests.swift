import XCTest
@testable import ExplorerCore

final class FileOpsTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("explorer-tests-\(UUID().uuidString)").normalizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    @discardableResult
    func file(_ path: String, _ text: String = "x") -> URL {
        let url = root.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: url.path, contents: Data(text.utf8))
        return url
    }

    @discardableResult
    func folder(_ path: String) -> URL {
        let url = root.appendingPathComponent(path)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func names(_ items: [TransferItem]) -> [String] { items.map(\.destination.lastPathComponent) }

    /// Stands in for the real Trash so tests never touch ~/.Trash.
    func fakeTrash(_ url: URL) throws -> URL {
        let bin = root.appendingPathComponent(".fake-trash/\(UUID().uuidString)")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let dest = bin.appendingPathComponent(url.lastPathComponent)
        try fm.moveItem(at: url, to: dest)
        return dest.normalizedFileURL
    }

    func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }

    func text(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

    // MARK: Undo

    func testUndoRedoRename() throws {
        let history = UndoHistory(trasher: fakeTrash)
        let a = file("a.txt")
        let b = try FileOps.rename(a, to: "b.txt")
        history.record(UndoGroup(title: "Rename", steps: [.moved(from: a.normalizedFileURL, to: b)]))

        let undone = try history.undo()
        XCTAssertEqual(undone?.restored.map(\.lastPathComponent), ["a.txt"])
        XCTAssertTrue(exists("a.txt"))
        XCTAssertFalse(exists("b.txt"))

        _ = try history.redo()
        XCTAssertTrue(exists("b.txt"))
        XCTAssertFalse(exists("a.txt"))
        XCTAssertEqual(history.undoStack.count, 1)
    }

    func testUndoCaseOnlyRename() throws {
        let history = UndoHistory(trasher: fakeTrash)
        let a = file("a.txt")
        let upper = try FileOps.rename(a, to: "A.txt")
        history.record(UndoGroup(title: "Rename", steps: [.moved(from: a.normalizedFileURL, to: upper)]))
        _ = try history.undo()
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).contains("a.txt"))
    }

    func testUndoDeleteRestoresFromTrash() throws {
        let history = UndoHistory(trasher: fakeTrash)
        file("doc.txt", "keep me")
        let result = FileOps.trash([root.appendingPathComponent("doc.txt")], trasher: fakeTrash)
        history.record(UndoGroup(title: "Delete", steps: result.steps))
        XCTAssertFalse(exists("doc.txt"))
        _ = try history.undo()
        XCTAssertEqual(text("doc.txt"), "keep me")
    }

    func testUndoCopyTrashesTheCopyAndRedoBringsItBack() throws {
        let history = UndoHistory(trasher: fakeTrash)
        let a = file("a.txt", "data")
        let plan = try FileOps.plan(sources: [a], into: root, mode: .copy) { _ in .skip }
        history.record(UndoGroup(title: "Copy", steps: FileOps.execute(plan, mode: .copy).steps))
        XCTAssertTrue(exists("a - Copy.txt"))
        _ = try history.undo()
        XCTAssertFalse(exists("a - Copy.txt"))
        XCTAssertTrue(exists("a.txt"))
        _ = try history.redo()
        XCTAssertEqual(text("a - Copy.txt"), "data")
    }

    func testUndoMoveWithReplacePutsBothBack() throws {
        let history = UndoHistory(trasher: fakeTrash)
        let src = file("from/a.txt", "new")
        file("to/a.txt", "old")
        let to = root.appendingPathComponent("to")
        let plan = try FileOps.plan(sources: [src], into: to, mode: .move) { _ in .replace }
        let result = FileOps.execute(plan, mode: .move, trasher: fakeTrash)
        history.record(UndoGroup(title: "Move", steps: result.steps))
        XCTAssertEqual(text("to/a.txt"), "new")
        XCTAssertFalse(exists("from/a.txt"))

        _ = try history.undo()
        XCTAssertEqual(text("from/a.txt"), "new")
        XCTAssertEqual(text("to/a.txt"), "old")
    }

    func testNewActionClearsRedo() throws {
        let history = UndoHistory(trasher: fakeTrash)
        let folder = try FileOps.createFolder(in: root)
        history.record(UndoGroup(title: "New folder", steps: [.created(folder)]))
        _ = try history.undo()
        XCTAssertEqual(history.redoStack.count, 1)
        let other = try FileOps.createFolder(in: root)
        history.record(UndoGroup(title: "New folder", steps: [.created(other)]))
        XCTAssertTrue(history.redoStack.isEmpty)
    }

    // MARK: Search

    func testSearchFindsMatchesInSubfoldersOnly() async throws {
        file("Report.txt")
        file("a/report-2025.pdf")
        file("a/b/old REPORT.doc")
        file("a/b/other.txt")
        file("a/.hidden-report")
        var found: [String] = []
        for await batch in FileOps.search(in: root, query: "report", showHidden: false, skipTopLevel: true) {
            found += batch.map(\.name)
        }
        XCTAssertEqual(Set(found), ["report-2025.pdf", "old REPORT.doc"])
    }

    func testSearchStopsAtTheLimit() async {
        for i in 0..<30 { file("d/match-\(i).txt") }
        var count = 0
        for await batch in FileOps.search(in: root, query: "match", showHidden: false, skipTopLevel: false, limit: 10) {
            count += batch.count
        }
        XCTAssertEqual(count, 10)
    }

    func testNewFolderAndTextFileNumbering() throws {
        XCTAssertEqual(try FileOps.createFolder(in: root).lastPathComponent, "New folder")
        XCTAssertEqual(try FileOps.createFolder(in: root).lastPathComponent, "New folder (2)")
        XCTAssertEqual(try FileOps.createTextFile(in: root).lastPathComponent, "New Text Document.txt")
        XCTAssertEqual(try FileOps.createTextFile(in: root).lastPathComponent, "New Text Document (2).txt")
    }

    func testCopyIntoSameFolderMakesWindowsStyleCopies() throws {
        let a = file("a.txt")
        let d = folder("docs")
        let first = try FileOps.plan(sources: [a, d], into: root, mode: .copy) { _ in XCTFail(); return .skip }
        XCTAssertEqual(names(first), ["a - Copy.txt", "docs - Copy"])
        _ = FileOps.execute(first, mode: .copy)
        let second = try FileOps.plan(sources: [a], into: root, mode: .copy) { _ in XCTFail(); return .skip }
        XCTAssertEqual(names(second), ["a - Copy (2).txt"])
    }

    func testMoveIntoSameFolderIsANoOp() throws {
        let a = file("a.txt")
        XCTAssertTrue(try FileOps.plan(sources: [a], into: root, mode: .move) { _ in .replace }.isEmpty)
    }

    func testPastingAFolderIntoItselfIsRefused() {
        let d = folder("d")
        folder("d/sub")
        for target in [d, d.appendingPathComponent("sub")] {
            XCTAssertThrowsError(try FileOps.plan(sources: [d], into: target, mode: .move) { _ in .skip }) {
                XCTAssertEqual($0 as? FileOpError, .destinationInsideSource("d"))
            }
        }
    }

    func testConflictChoices() throws {
        let src = file("from/a.txt", "new")
        file("to/a.txt", "old")
        let free = file("from/b.txt")
        let to = root.appendingPathComponent("to")

        var asked = 0
        let skip = try FileOps.plan(sources: [src, free], into: to, mode: .copy) { n in asked = n; return .skip }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(names(skip), ["b.txt"])

        let keep = try FileOps.plan(sources: [src], into: to, mode: .copy) { _ in .keepBoth }
        XCTAssertEqual(names(keep), ["a (2).txt"])

        let replace = try FileOps.plan(sources: [src], into: to, mode: .copy) { _ in .replace }
        XCTAssertEqual(replace.first?.replaceExisting, true)
        var removed: [String] = []
        let result = FileOps.execute(replace, mode: .copy, trasher: {
            removed.append($0.lastPathComponent)
            return try self.fakeTrash($0)
        })
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(removed, ["a.txt"])
        XCTAssertEqual(try String(contentsOf: to.appendingPathComponent("a.txt"), encoding: .utf8), "new")
    }

    func testTwoSourcesWithTheSameNameDoNotCollide() throws {
        let one = file("x/a.txt")
        let two = file("y/a.txt")
        let to = folder("to")
        let items = try FileOps.plan(sources: [one, two], into: to, mode: .copy) { _ in .replace }
        XCTAssertEqual(names(items), ["a.txt", "a (2).txt"])
    }

    func testExecuteMoveAndCopy() throws {
        let a = file("a.txt")
        let to = folder("to")
        let copy = FileOps.execute(try FileOps.plan(sources: [a], into: to, mode: .copy) { _ in .skip }, mode: .copy)
        XCTAssertEqual(copy.done.map(\.lastPathComponent), ["a.txt"])
        XCTAssertTrue(fm.fileExists(atPath: a.path))

        let b = file("b.txt")
        _ = FileOps.execute(try FileOps.plan(sources: [b], into: to, mode: .move) { _ in .skip }, mode: .move)
        XCTAssertFalse(fm.fileExists(atPath: b.path))
        XCTAssertTrue(fm.fileExists(atPath: to.appendingPathComponent("b.txt").path))
    }

    func testRename() throws {
        let a = file("a.txt")
        file("b.txt")
        XCTAssertThrowsError(try FileOps.rename(a, to: "b.txt")) { XCTAssertEqual($0 as? FileOpError, .nameExists("b.txt")) }
        XCTAssertThrowsError(try FileOps.rename(a, to: "  ")) { XCTAssertEqual($0 as? FileOpError, .emptyName) }
        XCTAssertThrowsError(try FileOps.rename(a, to: "x/y")) { XCTAssertEqual($0 as? FileOpError, .invalidName) }

        let upper = try FileOps.rename(a, to: "A.txt")
        XCTAssertEqual(upper.lastPathComponent, "A.txt")
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).contains("A.txt"))

        let renamed = try FileOps.rename(upper, to: "notes.md")
        XCTAssertTrue(fm.fileExists(atPath: renamed.path))
    }

    func testListingFlagsFoldersPackagesAndHiddenFiles() throws {
        file("doc.txt", "hello")
        file(".secret")
        folder("Folder")
        folder("Tool.app")

        let visible = try FileOps.list(root, showHidden: false)
        XCTAssertEqual(Set(visible.map(\.name)), ["doc.txt", "Folder", "Tool.app"])
        let byName = Dictionary(uniqueKeysWithValues: visible.map { ($0.name, $0) })
        XCTAssertEqual(byName["Folder"]?.isFolder, true)
        XCTAssertNil(byName["Folder"]?.size)
        XCTAssertEqual(byName["Tool.app"]?.isFolder, false)
        XCTAssertEqual(byName["doc.txt"]?.size, 5)

        let all = try FileOps.list(root, showHidden: true)
        XCTAssertEqual(all.first { $0.name == ".secret" }?.isHidden, true)
    }

    func testSizeInfo() {
        file("s/one.txt", "12345")
        file("s/deep/two.txt", "123")
        let info = FileOps.sizeInfo(of: [root.appendingPathComponent("s")])
        XCTAssertEqual(info.bytes, 8)
        XCTAssertEqual(info.files, 2)
        XCTAssertEqual(info.folders, 1)
    }

    // MARK: Progress and cancel

    func testCopyReportsFullProgress() throws {
        file("src/big.bin", String(repeating: "x", count: 300_000))
        file("src/sub/small.txt", "12345")
        let to = folder("to")
        let progress = TransferProgress()
        let plan = try FileOps.plan(sources: [root.appendingPathComponent("src")], into: to, mode: .copy) { _ in .skip }
        let result = FileOps.execute(plan, mode: .copy, progress: progress)
        XCTAssertFalse(result.cancelled)
        XCTAssertTrue(result.failures.isEmpty)
        let snap = progress.snapshot
        XCTAssertEqual(snap.totalBytes, 300_005)
        XCTAssertEqual(snap.doneBytes, 300_005)
        XCTAssertEqual(snap.itemsDone, 1)
        XCTAssertEqual(text("to/src/sub/small.txt"), "12345")
    }

    func testCancelledCopyLeavesNothingBehind() throws {
        let a = file("a.txt")
        let to = folder("to")
        let progress = TransferProgress()
        progress.cancel()
        let plan = try FileOps.plan(sources: [a], into: to, mode: .copy) { _ in .skip }
        let result = FileOps.execute(plan, mode: .copy, progress: progress)
        XCTAssertTrue(result.cancelled)
        XCTAssertTrue(result.steps.isEmpty)
        XCTAssertFalse(exists("to/a.txt"))
    }

    func testCopyWithProgressKeepsDatesAndCopiesFolders() throws {
        let src = file("dated.txt", "old")
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: src.path)
        let to = folder("to")
        let plan = try FileOps.plan(sources: [src], into: to, mode: .copy) { _ in .skip }
        _ = FileOps.execute(plan, mode: .copy, progress: TransferProgress())
        let copied = try fm.attributesOfItem(atPath: to.appendingPathComponent("dated.txt").path)
        XCTAssertEqual((copied[.modificationDate] as? Date)?.timeIntervalSince1970, old.timeIntervalSince1970)
    }

    // MARK: Archives

    func testCompressAndExtractRoundTrip() throws {
        let a = file("pack/a.txt", "alpha")
        let b = file("pack/docs/b.txt", "beta")
        let zip = Archives.zipDestination(for: [a, b.deletingLastPathComponent()])
        XCTAssertEqual(zip.lastPathComponent, "a.zip")
        try Archives.compress([a, b.deletingLastPathComponent()], to: zip)
        XCTAssertTrue(fm.fileExists(atPath: zip.path))

        let out = try Archives.extract(zip)
        XCTAssertEqual(out.lastPathComponent, "a") // two items inside → a folder named after the zip
        XCTAssertEqual(text("pack/a/a.txt"), "alpha")
        XCTAssertEqual(text("pack/a/docs/b.txt"), "beta")
    }

    func testExtractingASingleFolderDoesNotNestIt() throws {
        let photos = folder("x/Photos")
        file("x/Photos/one.txt", "1")
        let zip = Archives.zipDestination(for: [photos])
        XCTAssertEqual(zip.lastPathComponent, "Photos.zip")
        try Archives.compress([photos], to: zip)
        try fm.removeItem(at: photos)
        let out = try Archives.extract(zip)
        XCTAssertEqual(out.lastPathComponent, "Photos")
        XCTAssertEqual(text("x/Photos/one.txt"), "1")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("x").path).contains { $0.hasPrefix(".extracting") })
    }

    func testExtractTarGz() throws {
        file("t/notes.txt", "n")
        file("t/more.txt", "m")
        let tar = root.appendingPathComponent("t.tar.gz")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-czf", tar.path, "-C", root.appendingPathComponent("t").path, "notes.txt", "more.txt"]
        try p.run()
        p.waitUntilExit()
        XCTAssertTrue(Archives.isArchive(tar))
        XCTAssertEqual(Archives.baseName(of: tar), "t")
        let out = try Archives.extract(tar)
        XCTAssertEqual(out.lastPathComponent, "t (2)") // "t" already exists
        XCTAssertEqual(text("t (2)/notes.txt"), "n")
    }

    func testBrokenArchiveReportsAnError() {
        let bad = file("broken.zip", "not a zip")
        XCTAssertThrowsError(try Archives.extract(bad))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".extracting") })
    }
}
