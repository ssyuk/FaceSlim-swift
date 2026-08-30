import XCTest
@testable import FaceSlimCore

/// Port of the localization assertions in tests/test_accessibility.py.
final class I18nTests: XCTestCase {

    override func tearDown() {
        I18n.setLocale("en")
        super.tearDown()
    }

    func testDefaultLocalePassesTextThrough() {
        I18n.setLocale("en")
        XCTAssertEqual(tr("FaceSlim"), "FaceSlim")
        XCTAssertEqual(tr("Available Presets"), "Available Presets")
    }

    func testPseudoLocaleWrapsText() {
        I18n.setLocale("pseudo")
        XCTAssertEqual(tr("FaceSlim"), "[!! FaceSlim !!]")
        XCTAssertEqual(tr("Available Presets"), "[!! Available Presets !!]")
    }

    func testQpsIsTreatedAsPseudo() {
        I18n.setLocale("qps")
        XCTAssertEqual(tr("Stop"), "[!! Stop !!]")
    }

    func testLocaleIsNormalized() {
        I18n.setLocale("  PSEUDO  ")
        XCTAssertEqual(I18n.currentLocale(), "pseudo")
        I18n.setLocale("")
        XCTAssertEqual(I18n.currentLocale(), "en")
        I18n.setLocale(nil)
        XCTAssertEqual(I18n.currentLocale(), "en")
    }

    func testUnknownLocaleFallsBackToEnglishTable() {
        I18n.setLocale("ko")
        XCTAssertEqual(tr("Export Video"), "Export Video")
    }

    /// Mirrors `test_pseudo_locale_main_controls_fit_guardrails`: every main-UI
    /// string must still fit its widget once pseudo-localized.
    func testPseudoLocaleOverflowReportIsEmpty() {
        XCTAssertEqual(I18n.pseudoLocaleOverflowReport(), [])
    }

    func testOverflowReportDetectsTooLongStrings() {
        let report = I18n.pseudoLocaleOverflowReport(textLimits: ["Export Video": 5])
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(report.first?.text, "Export Video")
        XCTAssertEqual(report.first?.localized, "[!! Export Video !!]")
        XCTAssertEqual(report.first?.limit, 5)
    }

    func testTextLimitsCoverTheDocumentedControls() {
        XCTAssertEqual(I18n.mainUITextLimits.count, 17)
        XCTAssertEqual(I18n.mainUITextLimits["Webcam"], 24)
        XCTAssertEqual(I18n.mainUITextLimits["Before/After GIF"], 38)
    }
}
