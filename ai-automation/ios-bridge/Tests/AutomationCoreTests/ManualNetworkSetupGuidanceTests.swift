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

// Actual HTTP-backed planner, inert transport only. This is deliberately not
// a URLSession, account credential, provider or service. A 404 must never be
// turned into local guidance merely because the remote route is unavailable.
private actor GuidancePlanTransportSpy: PlanHTTPTransport {
    enum Response: Sendable {
        case status(Int)
        case network(URLError.Code)
    }

    private let response: Response
    private(set) var bodies: [Data] = []

    init(_ response: Response) { self.response = response }

    func send(requestBody: Data) async throws -> PlanHTTPResult {
        bodies.append(requestBody)
        switch response {
        case .status(let status):
            return PlanHTTPResult(statusCode: status, body: Data("{}".utf8))
        case .network(let code):
            throw URLError(code)
        }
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
        XCTAssertTrue(PlanHTTPStatusMessage.localized(503).contains("kullanılamıyor"))
        for status in [401, 409, 429, 500, 503] {
            XCTAssertNotEqual(PlanHTTPStatusMessage.localized(404), PlanHTTPStatusMessage.localized(status))
        }
    }

    // Semantic fixture matrix, independent of the implementation's private
    // arrays. Whole positive clauses vary trigger placement, the two action
    // orders, Turkish casing, punctuation, apostrophes and Wi-Fi hyphens.
    // No broader or fuzzy recognition is implied by this finite contract.
    private func equivalentWholeClauses() -> (positive: [String], negative: [String]) {
        let triggers = ["Evden çıktığımda", "Evimden ayrılırken",
                        "Evimin dışına çıkınca", "Evimden dışarı çıkınca"]
        let pairs = [("Wi-Fi'ı kapat", "mobil veriyi aç"),
                     ("Wi-Fi kapansın", "hücresel veri açılsın"),
                     ("WiFi'yi devre dışı bırak", "mobil veriyi etkinleştir")]
        let turkish = Locale(identifier: "tr_TR")
        var positive: [String] = []
        var negative: [String] = []

        for trigger in triggers {
            for (wifiOff, dataOn) in pairs {
                for (first, second) in [(wifiOff, dataOn), (dataOn, wifiOff)] {
                    for join in [" ve ", ", ", ","] {
                        let actions = first + join + second
                        for clause in [trigger + ", " + actions, actions + ", " + trigger] {
                            positive.append(clause)
                            positive.append(clause.uppercased(with: turkish) + ".")
                            positive.append("  " + clause
                                .replacingOccurrences(of: "-", with: "‑")
                                .replacingOccurrences(of: "'", with: "’") + ".  ")
                        }
                    }

                    let whole = trigger + " " + first + " ve " + second
                    // Refuse extra work, extra conditions, bare questions
                    // and ambiguous connectors; do not guess an action.
                    negative += [whole + " ve alarm kur",
                                 whole + " eğer pil düşükse",
                                 whole + "?",
                                 trigger + " " + first + " ama " + second,
                                 trigger + " " + first + " ya da " + second]
                }
            }
            // Explicit opposite actions, negation and incomplete instructions.
            negative += [trigger + " Wi-Fi'ı kapatma, mobil veriyi aç",
                         trigger + " Wi-Fi'ı kapat, mobil veriyi açma",
                         trigger + " Wi-Fi kapanmasın, mobil veri açılsın",
                         trigger + " Wi-Fi kapansın, mobil veri açılmasın",
                         trigger + " Wi-Fi'ı aç, mobil veriyi kapat",
                         trigger + " yalnızca mobil veriyi aç"]
        }
        for (wifiOff, dataOn) in pairs {
            negative += ["İşten ayrılınca " + wifiOff + " ve " + dataOn,
                         "Eve geldiğimde " + dataOn + " ve " + wifiOff]
        }
        negative.append("Evimden çıkınca Wi-Fi kapansın, mobil veri açılsın " +
                        String(repeating: "x", count: 513))
        return (positive, negative)
    }

    func testWholeClauseMatrixBypassesHTTPOnlyForExactManualGuidance() async throws {
        let fixtures = equivalentWholeClauses()
        XCTAssertEqual(fixtures.positive.count, 432)
        XCTAssertEqual(Set(fixtures.positive).count, fixtures.positive.count)
        XCTAssertEqual(fixtures.negative.count, 151)
        XCTAssertEqual(Set(fixtures.negative).count, fixtures.negative.count)

        let registry = try CapabilityRegistry.loadFromBundle()
        let transport = GuidancePlanTransportSpy(.status(404))
        let permissions = GuidancePermissionSpy(), setup = GuidanceSetupSpy()
        let handoff = MockShortcutsHandoff(), repository = InMemoryAutomationRepository()
        let planner = HTTPBackedPlanner(transport: transport, permissions: permissions)
        let machine = BuilderMachine(registry: registry, planner: planner,
            permissions: permissions, setup: setup,
            shortcutsHandoff: handoff, repository: repository,
            device: DeviceContext(osVersion: 26, hasCarPlay: false))
        await machine.open()

        for text in fixtures.positive {
            machine.setText(text)
            await machine.submit()
            XCTAssertEqual(machine.plannerFailure, .manualNetworkSetupRequired, text)
            guard case .capturing(let retained, let draft, let shown) = machine.step else {
                return XCTFail("Manual fixture must remain in capture: \(text)")
            }
            XCTAssertEqual(retained, text)
            XCTAssertNil(draft)
            XCTAssertTrue(shown)
        }
        let initialBodies = await transport.bodies
        let initialPermissionCalls = await permissions.calls
        XCTAssertTrue(initialBodies.isEmpty, "Manual matches must never POST even when the planner would return 404.")
        XCTAssertEqual(initialPermissionCalls, 0)

        for text in fixtures.negative {
            machine.setText(text)
            await machine.submit()
            XCTAssertEqual(machine.plannerFailure, .serverUnavailable(status: 404), text)
            guard case .capturing(let retained, let draft, let shown) = machine.step else {
                return XCTFail("HTTP failure must not construct a plan: \(text)")
            }
            XCTAssertEqual(retained, text)
            XCTAssertNil(draft)
            XCTAssertTrue(shown)
        }
        let bodies = await transport.bodies
        let texts = try bodies.map { body -> String in
            let row = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            return try XCTUnwrap(row["text"] as? String)
        }
        XCTAssertEqual(texts, fixtures.negative, "One original request per nonmatching clause, no automatic retry or invented fallback.")
        let granted = await permissions.calls
        let prepared = await setup.calls
        let opened = await handoff.openedURLs
        let records = await repository.list()
        XCTAssertEqual(granted, fixtures.negative.count)
        XCTAssertEqual(prepared, 0)
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(records.isEmpty)
    }

    func testRealBuilderHTTPErrorClassificationDoesNotBecomeManualGuideOrRetry() async throws {
        let registry = try CapabilityRegistry.loadFromBundle()
        let cases: [(GuidancePlanTransportSpy.Response, PlannerError)] = [
            (.status(401), .serverUnavailable(status: 401)),
            (.status(404), .serverUnavailable(status: 404)),
            (.status(409), .serverUnavailable(status: 409)),
            (.status(429), .serverUnavailable(status: 429)),
            (.status(500), .serverUnavailable(status: 500)),
            (.status(502), .providerUnavailable(message: "Sağlayıcı şu anda kullanılamıyor.")),
            (.status(503), .serverUnavailable(status: 503)),
            (.network(.timedOut), .requestTimedOut),
            (.network(.cannotConnectToHost), .plannerUnreachable(message: "Plan isteği tamamlanamadı."))
        ]

        for (response, expected) in cases {
            let transport = GuidancePlanTransportSpy(response)
            let permissions = GuidancePermissionSpy(), setup = GuidanceSetupSpy()
            let handoff = MockShortcutsHandoff(), repository = InMemoryAutomationRepository()
            let planner = HTTPBackedPlanner(transport: transport, permissions: permissions)
            let machine = BuilderMachine(registry: registry, planner: planner,
                permissions: permissions, setup: setup, shortcutsHandoff: handoff,
                repository: repository, device: DeviceContext(osVersion: 26, hasCarPlay: false))
            await machine.open()

            // This is a genuine planner-path instruction, not the manual
            // Wi-Fi/mobile-data guide. An unavailable backend may not silently
            // substitute a different operation or a misleading manual guide.
            machine.setText("Yarın sabah saat sekizde alarm kur")
            await machine.submit()
            XCTAssertEqual(machine.plannerFailure, expected)
            guard case .capturing(let retained, let draft, let shown) = machine.step else {
                return XCTFail("Planner failure must retain the request without a draft")
            }
            XCTAssertEqual(retained, "Yarın sabah saat sekizde alarm kur")
            XCTAssertNil(draft)
            XCTAssertTrue(shown)
            await machine.confirmUnderstanding()
            await machine.create()
            await machine.prepareHandoff()
            await machine.handOffToShortcuts()

            let bodies = await transport.bodies
            let permissionCalls = await permissions.calls
            let setupCalls = await setup.calls
            let handoffCalls = await handoff.openedURLs
            let records = await repository.list()
            XCTAssertEqual(bodies.count, 1)
            XCTAssertEqual(permissionCalls, 1)
            XCTAssertEqual(setupCalls, 0)
            XCTAssertTrue(handoffCalls.isEmpty)
            XCTAssertTrue(records.isEmpty)
        }
    }
}
