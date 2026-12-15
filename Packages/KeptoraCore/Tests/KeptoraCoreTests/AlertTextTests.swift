import XCTest
@testable import KeptoraCore

final class AlertTextTests: XCTestCase {
    func testFirstSentenceBecomesTitleAndRestBecomesDetail() {
        let parts = AlertText.split("Your selection changed. Review it again before removing items.")
        XCTAssertEqual(parts.title, "Your selection changed.")
        XCTAssertEqual(parts.detail, "Review it again before removing items.")
    }

    func testSingleSentenceHasNoDetail() {
        let parts = AlertText.split("Keptora Pro is unavailable right now")
        XCTAssertEqual(parts.title, "Keptora Pro is unavailable right now")
        XCTAssertNil(parts.detail)
    }

    func testTurkishAndTrailingSpacesAreHandled() {
        let parts = AlertText.split("  Seçiminiz değişti. Kaldırmadan önce tekrar inceleyin.  ")
        XCTAssertEqual(parts.title, "Seçiminiz değişti.")
        XCTAssertEqual(parts.detail, "Kaldırmadan önce tekrar inceleyin.")
    }

    func testOneSentenceEndingWithPeriodStaysWhole() {
        let parts = AlertText.split("Restore failed.")
        XCTAssertEqual(parts.title, "Restore failed.")
        XCTAssertNil(parts.detail)
    }

    func testFilenameExtensionDoesNotSplitSentence() {
        let parts = AlertText.split("Cannot open IMG_1024.HEIC. Try again.")
        XCTAssertEqual(parts.title, "Cannot open IMG_1024.HEIC.")
        XCTAssertEqual(parts.detail, "Try again.")
    }

    func testEarliestSentenceBreakWinsWhateverItsPunctuation() {
        let question = AlertText.split("Keep the original? It will stay in the recovery folder. Nothing was removed.")
        XCTAssertEqual(question.title, "Keep the original?")
        XCTAssertEqual(question.detail, "It will stay in the recovery folder. Nothing was removed.")
        let exclamation = AlertText.split("Done! Two items moved. One stayed.")
        XCTAssertEqual(exclamation.title, "Done!")
        XCTAssertEqual(exclamation.detail, "Two items moved. One stayed.")
    }
}
