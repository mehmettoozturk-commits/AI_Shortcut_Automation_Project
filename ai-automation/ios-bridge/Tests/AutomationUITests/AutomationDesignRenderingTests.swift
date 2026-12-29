import XCTest
import SwiftUI
import AutomationCore
@testable import AutomationUI

@MainActor
final class AutomationDesignRenderingTests: XCTestCase {
    /// Actual HomeView, all three restored tabs, synthetic in-memory services.
    /// Offscreen host rendering only, not iPhone pixels, app launch or UI automation.
    func testThreeHomeSectionsRenderDistinctBoundedPresentation() async throws {
        let registry = try CapabilityRegistry.loadFromBundle()
        let repository = InMemoryAutomationRepository()
        let machine = BuilderMachine(registry: registry,
            planner: MockPlanner(registry: registry),
            permissions: MockPermissionService(granted: []),
            setup: MockSetupService(), shortcutsHandoff: MockShortcutsHandoff(),
            repository: repository,
            device: DeviceContext(osVersion: 26, hasCarPlay: false))
        let model = BuilderViewModel(machine: machine, registry: registry, repository: repository)
        await model.start()
        var images = Set<Data>()
        for section in AutomationHomeSection.allCases {
            let home = HomeView(viewModel: model, text: .constant("Örnek metin"), section: .constant(section))
                .frame(width: 390, height: 844)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: home)
            renderer.proposedSize = ProposedViewSize(width: 390, height: 844)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 390)
            XCTAssertEqual(image.height, 844)
            let provider = try XCTUnwrap(image.dataProvider)
            let bytes = try XCTUnwrap(provider.data) as Data
            XCTAssertFalse(bytes.isEmpty)
            // Layout must differ when the actual tab changes, not merely a renamed state.
            XCTAssertTrue(images.insert(bytes).inserted, "Identical rendered surface for \(section)")
        }
        XCTAssertEqual(images.count, 3)
        let records = await repository.list()
        XCTAssertTrue(records.isEmpty, "Rendering must not create or install anything")
    }
}
