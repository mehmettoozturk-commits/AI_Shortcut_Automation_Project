import Foundation
import XCTest
@testable import AutomationCore

@MainActor
final class ShortcutTemplateURLTests: XCTestCase {
    private let id = String(repeating: "a", count: 32)
    private var draft: DraftAutomationPlan {
        DraftAutomationPlan(name: "Fixture",
            trigger: TriggerDTO(type: "ios.bluetooth.disconnected", device: nil),
            steps: [.action(type: "ios.notification.show", params: nil)])
    }
    private func fixtureRegistry(_ raw: String) throws -> CapabilityRegistry {
        let bundled = try CapabilityRegistry.loadFromBundle()
        let caps = bundled.capabilities.map { cap -> Capability in
            guard cap.id == "ios.notification.show" else { return cap }
            var copy = cap
            copy.template = ShortcutTemplate(iCloudURL: raw, suggestedName: "Fixture")
            return copy
        }
        return try CapabilityRegistry(capabilities: caps)
    }
    func testMalformedRegistryTemplatesNeverReachFakeHandoff() async throws {
        let valid = "https://www.icloud.com/shortcuts/" + id
        let invalid = [
            "http://www.icloud.com/shortcuts/" + id,
            "shortcuts://import-shortcut?url=" + valid,
            "https://icloud.com/shortcuts/" + id,
            "https://www.icloud.com.example.invalid/shortcuts/" + id,
            "https://www.icloud.com@fixture.invalid/shortcuts/" + id,
            "https://fixture@www.icloud.com/shortcuts/" + id,
            "https://www.icloud.com:443/shortcuts/" + id,
            valid + "?", valid + "?fixture=true", valid + "#", valid + "#fixture",
            valid + "/", valid + "/extra",
            "https://www.icloud.com/shortcuts//" + id,
            "https://www.icloud.com/shortcuts/../shortcuts/" + id,
            "https://www.icloud.com/%73hortcuts/" + id,
            "https://www.icloud.com/shortcuts/%61" + String(id.dropFirst()),
            "https://WWW.ICLOUD.COM/shortcuts/" + id,
            "https://www.icloud.com./shortcuts/" + id,
            "https://www.icloud.com/shortcuts/" + String(id.dropLast()),
            "https://www.icloud.com/shortcuts/" + String(repeating: "g", count: 32),
            "https://www.icloud.com/shortcuts/" + id.uppercased(),
            valid + "\n", " " + valid,
        ]
        for (index,raw) in invalid.enumerated() {
            XCTAssertNil(ShortcutTemplateURL.validated(raw), "Malformed fixture \(index)")
            let service = TemplateBackedSetupService(registry: try fixtureRegistry(raw))
            let handoff = MockShortcutsHandoff()
            let prepared = await service.prepare(draft)
            if case .ready(let url, _) = prepared {
                _ = await handoff.open(url) // in-memory fake, never OS
                XCTFail("Unexpected ready at malformed fixture \(index)")
            } else if case .noTemplateAvailable = prepared {
                // Expected fail closed.
            } else {
                XCTFail("Unexpected preparation result at fixture \(index)")
            }
            let opened = await handoff.openedURLs
            XCTAssertTrue(opened.isEmpty, "Malformed fixture \(index) reached mock")
        }
    }
    func testExactSyntheticAndBundledTemplatesPrepareWithoutOSOpen() async throws {
        let entries = [try fixtureRegistry("https://www.icloud.com/shortcuts/" + id),
                       try CapabilityRegistry.loadFromBundle()]
        for registry in entries {
            let service = TemplateBackedSetupService(registry: registry)
            let template = try XCTUnwrap(registry.find("ios.notification.show")?.template)
            guard case .ready(let url, let name) = await service.prepare(draft) else {
                return XCTFail("Expected exact supported registry template")
            }
            XCTAssertTrue(ShortcutTemplateURL.validated(template.iCloudURL) == url)
            XCTAssertTrue(url.absoluteString == template.iCloudURL)
            XCTAssertTrue(name == template.suggestedName)
            let handoff = MockShortcutsHandoff()
            let accepted = await handoff.open(url)
            XCTAssertTrue(accepted)
            let opened = await handoff.openedURLs
            XCTAssertTrue(opened == [url])
        }
    }
}
