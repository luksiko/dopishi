import XCTest
@testable import LangSwitcher

final class WordAlternativesEngineTests: XCTestCase {

    func testDerivesAlternativesExcludingCurrent() {
        let current = "привет"
        let allCandidates = ["привет", "приветствую", "приветствие", "приветик", "привет"]

        let alts = WordAlternativesEngine.alternatives(currentSuggestion: current, candidates: allCandidates, limit: 3)

        XCTAssertEqual(alts.count, 3)
        XCTAssertEqual(alts[0].text, "приветствую")
        XCTAssertEqual(alts[0].shortcut, "1")
        XCTAssertEqual(alts[1].text, "приветствие")
        XCTAssertEqual(alts[1].shortcut, "2")
        XCTAssertEqual(alts[2].text, "приветик")
        XCTAssertEqual(alts[2].shortcut, "3")
        XCTAssertFalse(alts.contains(where: { $0.text == current }))
    }

    func testCaseInsensitiveFilter() {
        let current = "Hello"
        let allCandidates = ["hello", "help", "helicopter"]

        let alts = WordAlternativesEngine.alternatives(currentSuggestion: current, candidates: allCandidates, limit: 2)

        XCTAssertEqual(alts.count, 2)
        XCTAssertEqual(alts[0].text, "help")
        XCTAssertEqual(alts[1].text, "helicopter")
    }

    func testEmptyWhenNoOtherCandidates() {
        let current = "привет"
        let allCandidates = ["привет", "Привет", " "]

        let alts = WordAlternativesEngine.alternatives(currentSuggestion: current, candidates: allCandidates)
        XCTAssertTrue(alts.isEmpty)
    }

    @MainActor
    func testWordAlternativesControllerAutoDismissesOnAppSwitch() async {
        let controller = WordAlternativesController()
        let alts = WordAlternativesEngine.alternatives(currentSuggestion: "привет", candidates: ["привет", "приветствую"])
        XCTAssertFalse(alts.isEmpty)
        controller.show(alternatives: alts, anchor: CGRect(x: 100, y: 100, width: 2, height: 16)) { _ in }
        XCTAssertTrue(controller.isVisible)

        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(controller.isVisible)
        controller.hide()
    }

    @MainActor
    func testWordAlternativesControllerCyclesWithoutExplicitAnchor() {
        let controller = WordAlternativesController()
        let alts = WordAlternativesEngine.alternatives(
            currentSuggestion: "привет",
            candidates: ["привет", "приветствую", "приветствие", "приветик"]
        )
        XCTAssertEqual(alts.count, 3)

        controller.show(alternatives: alts, anchor: CGRect(x: 120, y: 240, width: 2, height: 16)) { _ in }
        XCTAssertEqual(controller.selectedIndex, 0)

        controller.cycleNext()
        XCTAssertEqual(controller.selectedIndex, 1)

        controller.cyclePrevious()
        XCTAssertEqual(controller.selectedIndex, 0)

        controller.cyclePrevious()
        XCTAssertEqual(controller.selectedIndex, 2)

        controller.hide()
    }
}
