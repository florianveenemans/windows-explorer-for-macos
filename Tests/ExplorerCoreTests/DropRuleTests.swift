import XCTest
@testable import ExplorerCore

final class DropRuleTests: XCTestCase {
    private let everything: DropRule.Operations = [.copy, .move, .generic]

    private func decide(sameVolume: Bool, option: Bool = false,
                        allowed: DropRule.Operations) -> (DropRule.Operations, TransferMode)? {
        DropRule.decide(sameVolume: sameVolume, forceCopy: option, allowed: allowed).map { ($0.shown, $0.mode) }
    }

    func testSameDiskMovesAndOtherDiskCopies() {
        XCTAssertEqual(decide(sameVolume: true, allowed: everything)?.1, .move)
        XCTAssertEqual(decide(sameVolume: true, allowed: everything)?.0, .move)
        XCTAssertEqual(decide(sameVolume: false, allowed: everything)?.1, .copy)
        XCTAssertEqual(decide(sameVolume: false, allowed: everything)?.0, .copy)
    }

    func testOptionCopies() {
        XCTAssertEqual(decide(sameVolume: true, option: true, allowed: everything)?.1, .copy)
    }

    func testCopyOnlySourceIsNeverMoved() {
        // e.g. an app that lends its file for a copy: moving it would take it away from that app.
        let d = decide(sameVolume: true, allowed: [.copy])
        XCTAssertEqual(d?.0, .copy)
        XCTAssertEqual(d?.1, .copy)
    }

    func testMoveOnlySourceMovesEvenAcrossDisks() {
        let d = decide(sameVolume: false, allowed: [.move])
        XCTAssertEqual(d?.0, .move)
        XCTAssertEqual(d?.1, .move)
    }

    func testGenericOnlyLetsTheTargetDecide() {
        XCTAssertEqual(decide(sameVolume: true, allowed: [.generic])?.0, .generic)
        XCTAssertEqual(decide(sameVolume: true, allowed: [.generic])?.1, .move)
        XCTAssertEqual(decide(sameVolume: false, allowed: [.generic])?.1, .copy)
    }

    func testNothingAllowedRefusesTheDrop() {
        XCTAssertNil(decide(sameVolume: true, allowed: []))
    }
}
