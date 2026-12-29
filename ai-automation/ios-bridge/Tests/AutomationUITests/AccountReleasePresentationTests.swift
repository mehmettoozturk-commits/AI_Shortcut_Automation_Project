import XCTest
@testable import AutomationUI

final class AccountReleasePresentationTests: XCTestCase {
    func testActualBundleMetadataNotHardcodedRelease() {
        let info = ["CFBundleShortVersionString": "2.3.7", "CFBundleVersion": "42"]
        let presentation = AccountReleasePresentation(info: info)
        XCTAssertEqual(presentation.version, "2.3.7")
        XCTAssertEqual(presentation.build, "42")
        XCTAssertEqual(presentation.versionLine, "Sürüm 2.3.7 · Build 42")
    }

    func testUnknownMetadataIsIndependentAndNeverBackfilledFromHistory() {
        for invalid: Any in ["", "  ", "$(MARKETING_VERSION)", "1.2\n3", true, 42] {
            let presentation = AccountReleasePresentation(info: [
                "CFBundleShortVersionString": invalid, "CFBundleVersion": "9"
            ])
            XCTAssertEqual(presentation.versionLine, "Sürüm bilinmiyor · Build 9")
        }
        XCTAssertEqual(AccountReleasePresentation(info: [
            "CFBundleShortVersionString": "1.0.4", "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)"
        ]).versionLine, "Sürüm 1.0.4 · Build bilinmiyor")
        XCTAssertEqual(AccountReleasePresentation(info: nil).versionLine,
                       "Sürüm bilinmiyor · Build bilinmiyor")
    }

    func testProductHistoryCaptionsUseExistingAdaptiveSecondaryWithoutQAOverlay() throws {
        // Source-only regression guard. Actual normal/AX5 light and dark
        // rendered contrast is a separate accepted simulator receipt.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "Sources/AutomationUI/HomeView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("Text(AccountReleasePresentation.historyScope)\n                        .font(.caption)\n                        .foregroundStyle(AutomationTheme.secondary)"))
        XCTAssertTrue(source.contains("Text(note.evidence).font(.caption).foregroundStyle(AutomationTheme.secondary)"))
        XCTAssertFalse(source.contains("AUTOMATION_BATTERY_UI_QA_BUILD"))
        XCTAssertFalse(source.contains("voiceAvailableForThisBuild"))
    }

    func testProductNextVersionAgreesWithProjectMetadata() throws {
        let bridge = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = bridge.deletingLastPathComponent().appendingPathComponent("App")
        let spec = try String(contentsOf: app.appendingPathComponent("project.yml"), encoding: .utf8)
        let project = try String(contentsOf: app.appendingPathComponent(
            "AutomationApp.xcodeproj/project.pbxproj"), encoding: .utf8)
        XCTAssertTrue(spec.contains("MARKETING_VERSION: \"1.0.8\""))
        XCTAssertTrue(spec.contains("CURRENT_PROJECT_VERSION: \"13\""))
        XCTAssertEqual(project.components(separatedBy: "MARKETING_VERSION = 1.0.8;").count - 1, 2)
        XCTAssertEqual(project.components(separatedBy: "CURRENT_PROJECT_VERSION = 13;").count - 1, 2)
        XCTAssertEqual(project.components(separatedBy: "PRODUCT_BUNDLE_IDENTIFIER = com.aishortcut.AutomationApp;").count - 1, 2)
        XCTAssertFalse(project.contains("MARKETING_VERSION = 1.0.7;"))
        XCTAssertFalse(project.contains("MARKETING_VERSION = 1.0.6;"))
        XCTAssertFalse(project.contains("CURRENT_PROJECT_VERSION = 12;"))
        XCTAssertFalse(project.contains("CURRENT_PROJECT_VERSION = 11;"))
    }

    func testReleaseNotesAreHistoricalDevelopmentRecordsNotInstallClaims() {
        let notes = AccountReleasePresentation.history
        XCTAssertEqual(notes.map(\.identifier), ["1.0.8 (13)", "1.0.7 (12)", "1.0.6 (11)", "1.0.5 (10)", "1.0.4 (9)", "1.0.3 (8)", "1.0.2 (7)"])
        XCTAssertEqual(Set(notes.map(\.identifier)).count, notes.count)
        guard notes.count == 7 else { XCTFail("Expected seven release records"); return }
        XCTAssertTrue(notes[0].detail.contains("doğal Türkçe"))
        XCTAssertTrue(notes[0].detail.contains("elle kurulum"))
        XCTAssertTrue(notes[0].detail.contains("güvenli yeniden deneme"))
        XCTAssertTrue(notes[0].detail.contains("Otomatik ayar değiştirme yok"))
        XCTAssertTrue(notes[0].evidence.contains("fiziksel kabul doğrulanmadı"))
        XCTAssertTrue(notes[1].detail.contains("elle"))
        XCTAssertTrue(notes[1].detail.contains("doğrulanmadı"))
        XCTAssertTrue(notes[1].detail.contains("uç noktası"))
        XCTAssertTrue(notes[1].detail.contains("ayar değiştirilmedi"))
        XCTAssertTrue(notes[1].evidence.contains("fiziksel kabul doğrulanmadı"))
        XCTAssertTrue(notes[2].detail.contains("arka plana"))
        XCTAssertTrue(notes[2].detail.contains("yeniden"))
        XCTAssertTrue(notes[3].detail.contains("hesap"))
        XCTAssertTrue(notes[2].evidence.contains("fiziksel kabul doğrulanmadı"))
        XCTAssertTrue(notes[3].evidence.contains("fiziksel kabul doğrulanmadı"))
        XCTAssertTrue(notes[4].evidence.contains("fiziksel kabul doğrulanmadı"))
        XCTAssertTrue(notes[5].evidence.contains("fiziksel kabul doğrulanmadı"))
        XCTAssertTrue(notes[6].evidence.contains("Önceki fiziksel kurulum"))
        XCTAssertFalse(AccountReleasePresentation.historyScope.isEmpty)
    }
}
