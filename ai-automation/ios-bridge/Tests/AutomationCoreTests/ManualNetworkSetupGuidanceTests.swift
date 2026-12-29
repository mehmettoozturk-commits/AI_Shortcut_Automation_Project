import Foundation
import XCTest
@testable import AutomationCore

private actor GuidancePlannerSpy: Planner {
    private(set) var drafts: [DraftAutomationPlan?] = []
    nonisolated func resetConversation() {}
    func resetConversation() async {}
    func plan(text: String, existingDraft: DraftAutomationPlan?) async -> PlannerResult {
        drafts.append(existingDraft)
        return .notUnderstood
    }
}

private actor GuidancePermissionSpy: PermissionService {
    private(set) var calls = 0
    func grantedPermissions() async -> [String] { calls += 1; return [] }
    func request(_ permission: String) async -> Bool { calls += 1; return false }
}

private actor GuidanceSetupSpy: SetupService {
    private(set) var calls = 0
    func prepare(_ plan: DraftAutomationPlan) async -> PrepareResult {
        calls += 1
        return .noTemplateAvailable(reason: "Test spy")
    }
}

@MainActor
final class ManualNetworkSetupGuidanceTests: XCTestCase {
    func testDeviceSpellingAndOriginalSentenceReturnLocalGuidanceWithoutSideEffects() async throws {
        let registry = try CapabilityRegistry.loadFromBundle()
        let planner = GuidancePlannerSpy(), permissions = GuidancePermissionSpy()
        let setup = GuidanceSetupSpy(), handoff = MockShortcutsHandoff()
        let repository = InMemoryAutomationRepository()
        let machine = BuilderMachine(registry: registry, planner: planner,
            permissions: permissions, setup: setup,
            shortcutsHandoff: handoff, repository: repository,
            device: DeviceContext(osVersion: 26, hasCarPlay: false))
        await machine.open()
        for text in ["Evden çıktığımda Wi-Fi'ı kapat hücreseli aç",
                     " evden çıktığımda wi-fi’ı kapat hücreseli aç. ",
                     "Evden çıktığımda wifi kapat hücreseli aç",
                     "Evden çıktığımda wifi kapat hürceseli aç",
                     "Evden ayrılınca WiFi’yi kapatıp mobil veriyi aç",
                     "Evden çıkınca mobil veriyi aç, Wi-Fi'ı kapat",
                     "Evden çıkınca Wi‑Fi’ı kapat, mobil veriyi aç.",
                     "Evden çıkınca Wi-Fi'ı kapat, mobil veriyi aç.",
                     "Wi-Fi'yi kapat ve mobil veriyi aç evden ayrıldığımda",
                     "Evden ayrılırken wifi kapat, mobil interneti aç.",
                     "Evden çıkınca Wi-Fi'ı kapatıp hücresel veriyi açabilir misin?",
                     "Evden çıktığımda Wi-Fi'ı kapat hücreseli aç planlar mısın?",
                     "Evden dışarı çıkınca wifi kapatıp mobil veri aç",
                     "Evimin dışına çıktığımda,Wi‑Fi‘yi kapat ve hücresel veriyi aç",
                     "Evden çıkarken mobil interneti açıp wifi'yi kapatır mısın?",
                     "Evden ayrıldığım zaman,  mobil veriyi açıp wifi kapat",
                     "Evden çıktığım zaman WIFI kapat, hücreseli aç.",
                     "Evimden çıktığımda Wi-Fi kapansın, mobil veri açılsın",
                     "Evimden çıkınca mobil veri açılsın ve Wi-Fi kapansın.",
                     "Evimden ayrıldığımda Wi-Fi'yi devre dışı bırak, hücresel veriyi etkinleştir",
                     "Evimden ayrılırken mobil veriyi etkinleştirip Wi-Fi'yi devre dışı bırak",
                     "Wi-Fi'yi devre dışı bırakıp mobil veriyi etkinleştir evimden çıkınca",
                     "Evden çıkınca Wi-Fi'yi devre dışı bırakıp mobil veriyi etkinleştirebilir misin?",
                     "Evimden çıktığımda mobil interneti etkinleştirip WiFi'yi devre dışı bırakır mısın?",
                     "Evimden çıkarken Wi-Fi kapansın ve hücresel veri açılsın planlar mısın?",
                     "Evimden dışarı çıkınca WiFi kapansın, mobil veriyi etkinleştir"] {
            machine.setText(text)
            await machine.submit()
            XCTAssertEqual(machine.plannerFailure, .manualNetworkSetupRequired, "Manual fixture: \(text)")
            guard case .capturing(let retained, let draft, let shown) = machine.step else {
                return XCTFail("Manual guidance must stay outside executable setup")
            }
            XCTAssertEqual(retained, text)
            XCTAssertNil(draft)
            XCTAssertTrue(shown)
            await machine.confirmUnderstanding()
            await machine.create()
            await machine.prepareHandoff()
            await machine.handOffToShortcuts()
        }
        await machine.close()
        await machine.open()
        XCTAssertNil(machine.plannerFailure)
        let plannerCalls = await planner.drafts
        let permissionCalls = await permissions.calls
        let setupCalls = await setup.calls
        let handoffCalls = await handoff.openedURLs
        let records = await repository.list()
        XCTAssertTrue(plannerCalls.isEmpty)
        XCTAssertEqual(permissionCalls, 0)
        XCTAssertEqual(setupCalls, 0)
        XCTAssertTrue(handoffCalls.isEmpty)
        XCTAssertTrue(records.isEmpty)
    }

    func testUnrecognizedNegationExtraActionOtherTriggerAndQuestionsKeepPlannerPath() async throws {
        let registry = try CapabilityRegistry.loadFromBundle()
        let planner = GuidancePlannerSpy()
        let repository = InMemoryAutomationRepository()
        let machine = BuilderMachine(registry: registry, planner: planner,
            permissions: GuidancePermissionSpy(), setup: GuidanceSetupSpy(),
            shortcutsHandoff: MockShortcutsHandoff(), repository: repository,
            device: DeviceContext(osVersion: 26, hasCarPlay: false))
        await machine.open()
        let inputs = ["Evden çıktığımda Wi-Fi'ı kapatma hücreseli aç",
                      "Evden çıkınca Wi‑Fi’ı kapatma, mobil veriyi aç.",
                      "Evden çıkınca Wi-Fi'ı kapatma, mobil veriyi aç.",
                      "Evden çıktığımda wifi kapat hürceseli aç ve alarm kur",
                      "Eve gelince wifi kapat hürceseli aç",
                      "Evden çıktığımda Wi-Fi'ı aç hücreseli kapat",
                      "Evden çıktığımda wifi kapat hücreseli aç?",
                      "Evden çıktığımda wifi kapat hürceseli açma",
                      "Evden çıktığımda wifi kapat başka şeyi aç",
                      "Dışarı çıktığımda wifi kapat ve mobil veriyi aç",
                      "İşten ayrılınca WiFi'yi kapatıp mobil veriyi aç",
                      "Evden çıkınca ve işe varınca wifi kapat mobil veriyi aç",
                      "Evden çıkınca wifi kapat ama mobil veriyi aç",
                      "Evden çıkınca WiFi'yi kapatıp mobil veriyi aç eğer batarya düşükse",
                      "Evden çıkınca WiFi'yi kapatıp mobil veriyi aç ve alarm kur",
                      "Evden çıkınca mobil veriyi kapat Wi-Fi'yi aç",
                      "Evden çıkınca yalnızca wifi kapat",
                      "Evden çıkınca wifi kapatıp mobil veriyi açma",
                      "Evden çıkınca wifi kapatıp mobil veriyi açıp bluetooth aç",
                      "Evden çıkınca wifi kapatıp mobil veriyi aç planlar mısın ve alarm kur",
                      "Evimden çıkınca Wi-Fi kapanmasın, mobil veri açılsın.",
                      "Evimden çıkınca Wi-Fi kapansın, mobil veri açılmasın",
                      "Evimden çıkınca Wi-Fi'yi devre dışı bırakma, mobil veriyi etkinleştir",
                      "Evimden çıkınca Wi-Fi'yi devre dışı bırak, mobil veriyi etkinleştirme",
                      "Evimden çıkınca Wi-Fi etkinleşsin, mobil veri kapansın",
                      "Evimden çıkınca mobil veriyi devre dışı bırak, Wi-Fi'yi etkinleştir",
                      "Evimden çıkınca Wi-Fi kapansın, mobil veri açılsın ve bluetooth açılsın",
                      "Evimden çıkınca Wi-Fi kapansın ama mobil veri açılsın",
                      "Evimden çıkınca Wi-Fi kapansın, mobil veri açılsın?",
                      "Evimden çıkınca Wi-Fi kapansın ya da mobil veri açılsın.",
                      "Evimden çıkınca Wi-Fi kapansın, mobil veri açılsın eğer pil düşükse",
                      "Evimden çıkınca ve işe varınca Wi-Fi kapansın, mobil veri açılsın",
                      "Evimden çıkınca mobil veriyi etkinleştir",
                      "Eve geldiğimde Wi-Fi'yi devre dışı bırak, mobil veriyi etkinleştir",
                      "Evden çıkınca Wi-Fi kapansın, hücresel veri açılsın. Sonra alarm kur",
                      "Evden çıkınca Wi-Fi'yi devre dışı bırakıp mobil veriyi etkinleştir planlar mısın ve alarm kur",
                      "Evimden çıkınca Wi-Fi kapansın, mobil veri açılsın " + String(repeating: "x", count: 513)]
        for text in inputs {
            machine.setText(text)
            await machine.submit()
            XCTAssertNil(machine.plannerFailure, "Ordinary planner fixture: \(text)")
        }
        let calls = await planner.drafts
        let records = await repository.list()
        XCTAssertEqual(calls.count, inputs.count)
        XCTAssertTrue(records.isEmpty)
    }

    func testRevisionNeverUsesLocalFirstTurnGuidance() async throws {
        let original = Automation(id: "fixture", userId: "fixture", name: "Fixture",
            platform: .ios, status: .paused,
            trigger: TriggerDTO(type: "ios.battery.falls_below",params: ["level": AnyCodable(25.0)]),
            workflow: [], version: 1, createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0), requiresGuidedSetup: true,
            installStatus: .installed)
        let registry = try CapabilityRegistry.loadFromBundle(), planner = GuidancePlannerSpy()
        let repository = InMemoryAutomationRepository(seed: [original])
        let machine = BuilderMachine(registry: registry, planner: planner,
            permissions: GuidancePermissionSpy(), setup: GuidanceSetupSpy(),
            shortcutsHandoff: MockShortcutsHandoff(), repository: repository,
            device: DeviceContext(osVersion: 26, hasCarPlay: false))
        let opened = await machine.openRevision(of: original.id)
        XCTAssertTrue(opened)
        for text in ["Evden çıktığımda wifi kapat hürceseli aç",
                     "Evimden çıkınca Wi-Fi kapansın, mobil veri açılsın"] {
            machine.setText(text)
            await machine.submit()
            XCTAssertNil(machine.plannerFailure)
        }
        let calls = await planner.drafts
        let records = await repository.list()
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls.allSatisfy { $0?.name == original.name })
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.id, original.id)
        XCTAssertEqual(records.first?.installStatus, .installed)
    }

    func testGuideTextDoesNotAssertActionOrInstallation() {
        XCTAssertEqual(ManualNetworkSetupGuidance.title, "Elle kurulum bilgisi")
        let message = ManualNetworkSetupGuidance.message
        for text in ["evini kendin seç", "varsa", "Wi-Fi kapalı",
                     "hücresel veri açık", "doğrulanmadı", "Hiçbir ayar değiştirilmedi"] {
            XCTAssertTrue(message.contains(text))
        }
    }

    func test404RemainsDistinctFromOtherHTTPFailures() {
        XCTAssertTrue(PlanHTTPStatusMessage.localized(404).contains("bulunamadı"))
        XCTAssertNotEqual(PlanHTTPStatusMessage.localized(404), PlanHTTPStatusMessage.localized(500))
    }
}
