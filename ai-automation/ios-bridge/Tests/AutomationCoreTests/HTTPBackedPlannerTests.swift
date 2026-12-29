// Phase 4C — Swift -> Backend -> LLM'in ilk gerçek uçtan uca dikey dilimi.
//
// Hiçbir test gerçek Anthropic/HTTP ağ çağrısı yapmaz (TS tarafındaki
// Phase 4B fake-provider disiplini korunuyor, bkz.
// tests/llm-provider.test.ts) — `FakeTransport`, `PlanHTTPTransport`
// protokolünü sahte, önceden hazırlanmış (statusCode, body) çiftleriyle
// uygular ve gönderilen her istek gövdesini kaydeder.

import XCTest
@testable import AutomationCore

private actor FakeTransport: PlanHTTPTransport {
    private var responses: [PlanHTTPResult]
    private var failure: Error?
    private(set) var receivedBodies: [Data] = []
    private var index = 0

    init(responses: [PlanHTTPResult]) { self.responses = responses }
    init(throwing error: Error) {
        self.responses = []
        self.failure = error
    }

    func send(requestBody: Data) async throws -> PlanHTTPResult {
        receivedBodies.append(requestBody)
        if let failure { throw failure }
        guard index < responses.count else {
            throw URLError(.unknown)
        }
        defer { index += 1 }
        return responses[index]
    }
}

private func jsonData(_ string: String) -> Data { Data(string.utf8) }

private func jsonObject(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

@MainActor
final class HTTPBackedPlannerTests: XCTestCase {
    func makeRegistry() throws -> CapabilityRegistry {
        try CapabilityRegistry.loadFromBundle()
    }

    // MARK: - Test A — basit plan
    // "Pil yüzde 20'ye düşünce bana haber ver" -> tek turda tam bir plan.
    // EN ÖNEMLİ TEST (kullanıcının kendi ifadesiyle): draft.steps'teki
    // capability id'nin HTTPBackedPlanner'ın KENDİ kodundan değil,
    // backend'in JSON yanıtından geldiğini kanıtlar — bu dosya o id'yi
    // hiç bilmez/üretmez, yalnızca TAŞIR (bkz. testNoCapabilityIdHardcoded).
    func testA_simplePlan() async throws {
        let response = jsonData("""
        {
          "status": "plan",
          "plan": {
            "name": "Bildirim gönderir",
            "trigger": { "type": "ios.battery.falls_below", "device": null, "params": { "level": 20, "condition": "below" } },
            "steps": [ { "type": "ios.notification.show" } ],
            "missing": [],
            "answers": {}
          },
          "validation": { "stage": "complete", "ok": true, "issues": [] },
          "conversation": { "marker": "turnA" }
        }
        """)
        let transport = FakeTransport(responses: [PlanHTTPResult(statusCode: 200, body: response)])
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))

        let result = await planner.plan(text: "Pil yüzde 20'ye düşünce bana haber ver", existingDraft: nil)
        guard case .plan(let draft) = result else { return XCTFail("plan bekleniyordu") }

        XCTAssertEqual(draft.trigger.type, "ios.battery.falls_below")
        // Bu string HTTPBackedPlanner.swift kaynak kodunda HİÇBİR YERDE
        // geçmez (bkz. testNoCapabilityIdHardcoded) — yalnızca bu JSON
        // yanıtından geldi.
        XCTAssertEqual(draft.steps, [.action(type: "ios.notification.show", params: nil)])
        let lastError = await planner.lastError
        XCTAssertNil(lastError)
    }

    func testBatteryLinkingInstructionsUseIOS27ShortcutAutomationFlow() async throws {
        let response = jsonData("""
        {
          "status": "plan",
          "plan": {
            "name": "Bildirim gönderir",
            "trigger": { "type": "ios.battery.falls_below", "params": { "level": 20, "condition": "below" } },
            "steps": [ { "type": "ios.notification.show" } ],
            "missing": [],
            "answers": {}
          },
          "validation": { "stage": "complete", "ok": true, "issues": [] },
          "conversation": {}
        }
        """)
        let registry = try makeRegistry()

        for osVersion in [26, 27] {
            let permissions = MockPermissionService(granted: [], autoGrant: false)
            let machine = BuilderMachine(
                registry: registry,
                planner: HTTPBackedPlanner(
                    transport: FakeTransport(responses: [PlanHTTPResult(statusCode: 200, body: response)]),
                    permissions: permissions
                ),
                permissions: permissions,
                setup: MockSetupService(),
                shortcutsHandoff: MockShortcutsHandoff(),
                repository: InMemoryAutomationRepository(),
                device: DeviceContext(osVersion: osVersion, hasCarPlay: nil)
            )
            await machine.open()
            machine.setText("Pil yüzde 20'ye düşünce bana haber ver")
            await machine.submit()
            await machine.confirmUnderstanding()
            await machine.create()
            await machine.prepareHandoff()
            await machine.handOffToShortcuts()
            await machine.confirmShortcutAdded()

            guard case .linkingTrigger(_, _, let steps) = machine.step else {
                return XCTFail("iOS \(osVersion): tetikleyici bağlama ekranı bekleniyordu")
            }
            if osVersion >= 27 {
                XCTAssertTrue(steps.joined().contains("Düzenle > Otomasyon > Pil Seviyesi"))
                XCTAssertTrue(steps.joined().contains("Altına Düşerse"))
                XCTAssertFalse(steps.joined().contains("Sağ üstten +"))
            } else {
                XCTAssertTrue(steps.joined().contains("Sağ üstten +"))
            }
        }
    }

    // MARK: - Test B — clarification (AM/PM belirsizliği)
    // Backend `needs_clarification` döndüğünde, `conversation.currentPlan`
    // (backend'in ZATEN çözdüğü tam taslak, `missing` dahil) `.plan(...)`
    // olarak Swift'e aktarılır — TS `NluPlannerAdapter`'ın aynı deseni.
    func testB_clarificationExposesPendingQuestionViaCurrentPlan() async throws {
        let response = jsonData("""
        {
          "status": "needs_clarification",
          "question": { "id": "time_of_day", "kind": "trigger", "question": "Sabah 9 mu, akşam 9 mu?", "options": ["Sabah", "Akşam"], "optional": false },
          "conversation": {
            "lastMissingField": "time_of_day",
            "currentPlan": {
              "name": "Bildirim gönderir",
              "trigger": { "type": "time", "device": null, "params": {} },
              "steps": [ { "type": "ios.notification.show" } ],
              "missing": [ { "id": "time_of_day", "kind": "trigger", "question": "Sabah 9 mu, akşam 9 mu?", "options": ["Sabah", "Akşam"], "optional": false } ],
              "answers": {}
            }
          }
        }
        """)
        let transport = FakeTransport(responses: [PlanHTTPResult(statusCode: 200, body: response)])
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))

        let result = await planner.plan(text: "9'da hatırlat.", existingDraft: nil)
        guard case .plan(let draft) = result else { return XCTFail("plan (eksik bilgili taslak) bekleniyordu") }
        XCTAssertEqual(draft.missing.first?.id, "time_of_day")
        XCTAssertEqual(draft.missing.first?.options, ["Sabah", "Akşam"])
    }

    /// The actual backend can return a not-yet-validated battery clarification
    /// with null level. Local UI answers must resolve that typed parameter,
    /// not just mark an answer string before offering setup.
    private func batteryClarificationFixture(optional: Bool = false, levelJSON: String = "null",
        conditionJSON: String = "\"below\"", answersJSON: String = "{}",
        requireMissing: Bool = true) async throws -> (BuilderMachine, InMemoryAutomationRepository, FakeTransport, MockShortcutsHandoff) {
        let response = jsonData("""
        {
          "status": "needs_clarification",
          "question": { "id": "battery_level", "kind": "trigger", "question": "Pil yüzde kaça düşünce?", "options": ["%10", "%20", "%30"], "optional": \(optional) },
          "conversation": {
            "lastMissingField": "battery_level",
            "currentPlan": {
              "name": "Bildirim gönderir",
              "trigger": { "type": "ios.battery.falls_below", "device": null, "params": { "level": \(levelJSON), "condition": \(conditionJSON) } },
              "steps": [ { "type": "ios.notification.show" } ],
              "missing": [ { "id": "battery_level", "kind": "trigger", "question": "Pil yüzde kaça düşünce?", "options": ["%10", "%20", "%30"], "optional": \(optional) } ],
              "answers": \(answersJSON)
            }
          }
        }
        """)
        let registry = try makeRegistry()
        let transport = FakeTransport(responses: [PlanHTTPResult(statusCode: 200, body: response)])
        let permissions = MockPermissionService(granted: [], autoGrant: false)
        let repo = InMemoryAutomationRepository()
        let handoff = MockShortcutsHandoff()
        let machine = BuilderMachine(registry: registry,
            planner: HTTPBackedPlanner(transport: transport, permissions: permissions),
            permissions: permissions, setup: TemplateBackedSetupService(registry: registry),
            shortcutsHandoff: handoff, repository: repo,
            device: DeviceContext(osVersion: 27, hasCarPlay: nil))
        await machine.open(); machine.setText("Pil düşünce bana haber ver.")
        await machine.submit(); await machine.confirmUnderstanding()
        if requireMissing {
            guard case .missingInfo(_, let question) = machine.step, question.id == "battery_level" else {
                XCTFail("Fixture did not reach battery clarification")
                throw NSError(domain: "battery fixture", code: 1)
            }
        }
        return (machine, repo, transport, handoff)
    }

    func testBatteryClarificationResolvesTypedLevelBeforePreviewAndSetup() async throws {
        let (machine, repo, transport, handoff) = try await batteryClarificationFixture()
        await machine.answerMissingInfo("%20")
        guard case .previewConfirm(let draft, _, _) = machine.step else { return XCTFail("resolved preview expected") }
        XCTAssertEqual(draft.trigger.params?["level"]?.value as? Int, 20)
        XCTAssertEqual(draft.trigger.params?["condition"]?.value as? String, "below")
        XCTAssertEqual(try makeRegistry().triggerDescription(draft.trigger), "Pil %20 altına düşünce")
        await machine.create()
        await machine.prepareHandoff()
        let unopened = await handoff.openedURLs
        XCTAssertTrue(unopened.isEmpty)
        let pending = await repo.list()
        XCTAssertEqual(pending.first?.installStatus, .pendingUser)
        XCTAssertEqual(pending.first?.trigger.params?["level"]?.value as? Int, 20)
        let requestCount = await transport.receivedBodies.count
        XCTAssertEqual(requestCount, 1, "no live or second planner operation for local clarification")
    }

    func testBatteryClarificationInvalidAnswerCannotPublishPreviewOrPendingRecord() async throws {
        let (machine, repo, _, handoff) = try await batteryClarificationFixture()
        for invalid in ["%101", "-1", "20.5", "abc", "", "20 ve 30", "２０", "20\n", "%\t20", "2\u{200B}0", "+20", "true", "yüzde20", "%20%"] {
            await machine.answerMissingInfo(invalid)
            guard case .missingInfo(let draft, let question) = machine.step else {
                return XCTFail("invalid answer must remain unresolved: \(invalid)")
            }
            XCTAssertEqual(question.id, "battery_level")
            XCTAssertNil(draft.answers["battery_level"])
            await machine.create()
            let records = await repo.list()
            let opened = await handoff.openedURLs
            XCTAssertTrue(records.isEmpty)
            XCTAssertTrue(opened.isEmpty)
        }
    }

    func testBatteryAnswerValidationAppearsOnlyAfterRejectAndClearsOnFreshFlow() async throws {
        let (machine, repo, _, handoff) = try await batteryClarificationFixture()
        XCTAssertNil(machine.batteryAnswerValidationMessage)
        await machine.answerMissingInfo("%101")
        XCTAssertEqual(machine.batteryAnswerValidationMessage, "0–100 arasında bir tam sayı gir.")
        machine.clearBatteryAnswerValidation()
        XCTAssertNil(machine.batteryAnswerValidationMessage)
        await machine.answerMissingInfo("20.5")
        XCTAssertNotNil(machine.batteryAnswerValidationMessage)
        await machine.answerMissingInfo("%20")
        XCTAssertNil(machine.batteryAnswerValidationMessage)
        guard case .previewConfirm = machine.step else { return XCTFail("valid answer did not preview") }
        machine.edit()
        XCTAssertNil(machine.batteryAnswerValidationMessage)
        await machine.answerMissingInfo("-1")
        XCTAssertNotNil(machine.batteryAnswerValidationMessage)
        await machine.close()
        XCTAssertNil(machine.batteryAnswerValidationMessage)
        await machine.open()
        XCTAssertNil(machine.batteryAnswerValidationMessage)
        let records = await repo.list(); let opened = await handoff.openedURLs
        XCTAssertTrue(records.isEmpty); XCTAssertTrue(opened.isEmpty)
    }

    func testBatteryClarificationCanonicalBoundsAndReanswer() async throws {
        let (machine, _, _, _) = try await batteryClarificationFixture()
        for (answer, expected) in [("0", 0), ("% 100", 100), (" YÜZDE 30 ", 30), ("%20", 20)] {
            await machine.answerMissingInfo(answer)
            guard case .previewConfirm(let draft, _, _) = machine.step else { return XCTFail("canonical answer rejected") }
            XCTAssertEqual(draft.trigger.params?["level"]?.value as? Int, expected)
            XCTAssertEqual(draft.trigger.params?["condition"]?.value as? String, "below")
            machine.edit()
            guard case .missingInfo(let reopened, _) = machine.step else { return XCTFail("answer edit must reopen question") }
            XCTAssertNil(reopened.answers["battery_level"])
        }
    }

    func testBatteryClarificationCannotSkipRequiredLevelEvenIfMarkedOptional() async throws {
        let (machine, repo, _, handoff) = try await batteryClarificationFixture(optional: true)
        await machine.skipMissingInfo()
        guard case .missingInfo(let draft, let question) = machine.step else {
            return XCTFail("required battery level cannot be skipped")
        }
        XCTAssertEqual(question.id, "battery_level")
        XCTAssertNil(draft.answers["battery_level"])
        await machine.create()
        let records = await repo.list(); let opened = await handoff.openedURLs
        XCTAssertTrue(records.isEmpty); XCTAssertTrue(opened.isEmpty)
    }

    func testBatteryClarificationPreansweredNullOrMismatchRequiresFreshAnswer() async throws {
        for levelJSON in ["null", "10", "20.5", "true", "\"20\"", "101"] {
            let (machine, repo, _, handoff) = try await batteryClarificationFixture(levelJSON: levelJSON,
                answersJSON: #"{"battery_level":"%20"}"#, requireMissing: false)
            guard case .missingInfo(let draft, let question) = machine.step else {
                return XCTFail("unmatched preanswered level must reopen question: \(levelJSON)")
            }
            XCTAssertEqual(question.id, "battery_level")
            XCTAssertNil(draft.answers["battery_level"])
            await machine.create()
            let before = await repo.list(); let unopened = await handoff.openedURLs
            XCTAssertTrue(before.isEmpty); XCTAssertTrue(unopened.isEmpty)
            await machine.answerMissingInfo("%30")
            guard case .previewConfirm(let resolved, _, _) = machine.step else { return XCTFail("fresh explicit answer should repair level") }
            XCTAssertEqual(resolved.trigger.params?["level"]?.value as? Int, 30)
        }
    }

    func testBatteryClarificationInvalidConditionCannotReachPreviewOrCreate() async throws {
        for conditionJSON in ["null", "\"equals\"", "true", "\"unsupported\""] {
            let (machine, repo, _, handoff) = try await batteryClarificationFixture(levelJSON: "20", conditionJSON: conditionJSON,
                answersJSON: #"{"battery_level":"%20"}"#, requireMissing: false)
            guard case .validationBlocked = machine.step else { return XCTFail("invalid condition must be blocked") }
            await machine.create(); await machine.prepareHandoff()
            let records = await repo.list(); let opened = await handoff.openedURLs
            XCTAssertTrue(records.isEmpty); XCTAssertTrue(opened.isEmpty)
        }
    }

    func testBatteryClarificationConsistentTypedAnswerStillRequiresExplicitCreate() async throws {
        let (machine, repo, _, handoff) = try await batteryClarificationFixture(levelJSON: "20", conditionJSON: "\"above\"",
            answersJSON: #"{"battery_level":"%20"}"#, requireMissing: false)
        guard case .previewConfirm(let draft, _, _) = machine.step else { return XCTFail("consistent typed answer may preview") }
        XCTAssertEqual(try makeRegistry().triggerDescription(draft.trigger), "Pil %20 üstüne çıkınca")
        let before = await repo.list(); XCTAssertTrue(before.isEmpty)
        await machine.create()
        let records = await repo.list(); let opened = await handoff.openedURLs
        XCTAssertEqual(records.first?.installStatus,.pendingUser)
        XCTAssertTrue(opened.isEmpty)
    }

    // MARK: - Test C — çok turlu düzeltme: yalnızca araç değişmeli
    // En kritik doğrulama: HTTPBackedPlanner her turda YALNIZCA son
    // cümleyi değil, bir önceki yanıttan aldığı `conversation`'ı AYNEN
    // geri göndermeli (backend durumsuz — bkz. docs/api.md §2).
    func testC_multiTurnCorrection_onlyVehicleChangesAndConversationIsThreaded() async throws {
        let turn1Response = jsonData("""
        {
          "status": "needs_clarification",
          "conversation": {
            "marker": "turn1",
            "currentPlan": {
              "name": "Klimayı/ön ısıtmasını başlatır",
              "trigger": { "type": "ios.bluetooth.disconnected", "device": null, "params": {} },
              "steps": [ { "type": "tesla.climate.start" } ],
              "missing": [ { "id": "vehicle", "kind": "device_or_person", "question": "Hangi aracı kullanalım?", "options": ["Tesla Model Y", "Tesla Model 3"], "optional": false } ],
              "answers": {}
            }
          }
        }
        """)
        let turn2Response = jsonData("""
        {
          "status": "plan",
          "plan": {
            "name": "Klimayı/ön ısıtmasını başlatır",
            "trigger": { "type": "ios.bluetooth.disconnected", "device": "Tesla Model Y", "params": {} },
            "steps": [ { "type": "tesla.climate.start" } ],
            "missing": [],
            "answers": { "vehicle": "Tesla Model Y" }
          },
          "validation": { "stage": "complete", "ok": true, "issues": [] },
          "conversation": { "marker": "turn2" }
        }
        """)
        let turn3Response = jsonData("""
        {
          "status": "plan",
          "plan": {
            "name": "Klimayı/ön ısıtmasını başlatır",
            "trigger": { "type": "ios.bluetooth.disconnected", "device": "Tesla Model 3", "params": {} },
            "steps": [ { "type": "tesla.climate.start" } ],
            "missing": [],
            "answers": { "vehicle": "Tesla Model 3" }
          },
          "validation": { "stage": "complete", "ok": true, "issues": [] },
          "conversation": { "marker": "turn3" }
        }
        """)
        let transport = FakeTransport(responses: [
            PlanHTTPResult(statusCode: 200, body: turn1Response),
            PlanHTTPResult(statusCode: 200, body: turn2Response),
            PlanHTTPResult(statusCode: 200, body: turn3Response),
        ])
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))

        let first = await planner.plan(text: "Arabadan inince klimayı aç.", existingDraft: nil)
        guard case .plan(let draft1) = first else { return XCTFail("plan bekleniyordu (turn 1)") }
        XCTAssertEqual(draft1.missing.first?.id, "vehicle")

        let second = await planner.plan(text: "Tesla Model Y.", existingDraft: draft1)
        guard case .plan(let draft2) = second else { return XCTFail("plan bekleniyordu (turn 2)") }
        XCTAssertEqual(draft2.trigger.device, "Tesla Model Y")
        XCTAssertEqual(draft2.trigger.type, "ios.bluetooth.disconnected")
        XCTAssertEqual(draft2.steps, [.action(type: "tesla.climate.start", params: nil)])

        let third = await planner.plan(text: "Hayır, Model 3.", existingDraft: draft2)
        guard case .plan(let draft3) = third else { return XCTFail("plan bekleniyordu (turn 3)") }
        XCTAssertEqual(draft3.trigger.device, "Tesla Model 3")
        // Tetikleyici ve eylem KORUNUR — yalnızca araç değişti.
        XCTAssertEqual(draft3.trigger.type, "ios.bluetooth.disconnected")
        XCTAssertEqual(draft3.steps, [.action(type: "tesla.climate.start", params: nil)])

        // Bağlam gerçekten TAŞINDI mı? 2. istek, 1. yanıtın `conversation`
        // alanını AYNEN içermeli; 3. istek 2. yanıtınkini.
        let bodies = await transport.receivedBodies
        XCTAssertEqual(bodies.count, 3)
        let sentConversation2 = jsonObject(bodies[1])?["conversation"] as? [String: Any]
        let turn1Conversation = jsonObject(turn1Response)?["conversation"] as? [String: Any]
        XCTAssertEqual(sentConversation2?["marker"] as? String, turn1Conversation?["marker"] as? String)
        XCTAssertEqual(sentConversation2?["marker"] as? String, "turn1")

        let sentConversation3 = jsonObject(bodies[2])?["conversation"] as? [String: Any]
        XCTAssertEqual(sentConversation3?["marker"] as? String, "turn2")

        // İlk istek (turn 1) henüz hiçbir konuşma taşımamalı.
        XCTAssertNil(jsonObject(bodies[0])?["conversation"])
    }

    // MARK: - Test D — unsupported: Swift bunu doğru göstermeli
    // Backend'in ÇÖZDÜĞÜ capability id (`tesla.camera_action`) ve
    // tetikleyici (`ios.bluetooth.disconnected`) sahte bir taslağa gömülür;
    // BuilderMachine'in KENDİ registry kontrolü (Mocks.swift/MockPlanner
    // akışlarında zaten test edilen, değişmeyen mekanizma) bunu doğru
    // `.unsupported` adımına çevirir — HTTPBackedPlanner bu id'nin ANLAMINI
    // hiç yorumlamaz.
    func testD_unsupportedFlowsThroughBuilderMachineAsUnsupportedStep() async throws {
        let response = jsonData("""
        {
          "status": "unsupported",
          "capability": "tesla.camera_action",
          "alternatives": [],
          "reason": "Tesla'nın canlı kamera görüntüleme özelliği iPhone Shortcuts entegrasyonunda bulunmuyor.",
          "trigger": "ios.bluetooth.disconnected",
          "conversation": { "marker": "turnD" }
        }
        """)
        let transport = FakeTransport(responses: [PlanHTTPResult(statusCode: 200, body: response)])
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))
        let registry = try makeRegistry()

        let machine = BuilderMachine(
            registry: registry,
            planner: planner,
            permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]),
            setup: MockSetupService(),
            shortcutsHandoff: MockShortcutsHandoff(),
            repository: InMemoryAutomationRepository(),
            device: DeviceContext(osVersion: 26, hasCarPlay: false)
        )

        await machine.open()
        machine.setText("Arabadan inince Tesla canlı kamerayı aç")
        await machine.submit()

        guard case .unsupported(_, let message, let alternatives, _) = machine.step else {
            return XCTFail("unsupported bekleniyordu, gelen: \(machine.step)")
        }
        XCTAssertTrue(message.contains("Shortcuts"))
        // Alternatifler Swift'in KENDİ registry'sinden türetildi (backend'in
        // gönderdiği [] listesinden DEĞİL) — architecture: capability
        // kararının sahibi backend, ama BuilderMachine + registry
        // ÇALIŞTIRILABİLİRLİK kararını kendi verisiyle teyit eder.
        XCTAssertFalse(alternatives.contains { $0.id == "tesla.camera_action" })
    }

    // MARK: - Test E — provider error, domain-level state olarak ayrı
    func testE_providerErrorSurfacesAsDistinctDomainStateNotGenericFailure() async throws {
        let response = jsonData("""
        { "status": "provider_error", "message": "LLM isteği başarısız oldu (test).", "conversation": { "marker": "turnE" } }
        """)
        let transport = FakeTransport(responses: [PlanHTTPResult(statusCode: 502, body: response)])
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))

        let result = await planner.plan(text: "herhangi bir şey", existingDraft: nil)
        XCTAssertEqual(result, .notUnderstood)
        let lastError = await planner.lastError
        XCTAssertEqual(lastError, .providerUnavailable(message: "LLM isteği başarısız oldu (test)."))
    }

    // MARK: - Hata eşlemesi tablosunun geri kalanı (400 / 422 / timeout)

    func test400_invalidRequestIsDistinctFromNotUnderstood() async throws {
        let response = jsonData(#"{ "error": "text alanı eksik." }"#)
        let transport = FakeTransport(responses: [PlanHTTPResult(statusCode: 400, body: response)])
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))

        let result = await planner.plan(text: "", existingDraft: nil)
        XCTAssertEqual(result, .notUnderstood)
        let lastError = await planner.lastError
        XCTAssertEqual(lastError, .invalidRequest(message: "text alanı eksik."))
    }

    func test422_validationFailedCarriesIssues() async throws {
        let response = jsonData("""
        {
          "status": "plan",
          "plan": {
            "name": "Sentry Mode",
            "trigger": { "type": "ios.bluetooth.disconnected", "device": "Tesla Model Y", "params": {} },
            "steps": [ { "type": "tesla.sentry_mode.toggle" } ],
            "missing": [],
            "answers": {}
          },
          "validation": { "stage": "permission", "ok": false, "issues": [ { "code": "missing_permission", "path": "ios.bluetooth.disconnected", "message": "Bluetooth izni gerekli." } ] },
          "conversation": {}
        }
        """)
        let transport = FakeTransport(responses: [PlanHTTPResult(statusCode: 422, body: response)])
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))

        let result = await planner.plan(text: "Arabadan inince Sentry Mode'u aç", existingDraft: nil)
        guard case .validationBlocked(let draft, let issues) = result else {
            return XCTFail("422 planı kaybetmeden bloke etmeli")
        }
        XCTAssertEqual(draft.trigger.type, "ios.bluetooth.disconnected")
        XCTAssertEqual(issues.map(\.code), ["missing_permission"])
        XCTAssertEqual(issues.map(\.path), ["ios.bluetooth.disconnected"])
        let lastError = await planner.lastError
        XCTAssertEqual(lastError, .validationFailed(issues: ["Bluetooth izni gerekli."]))
    }

    func test422DraftIsVisibleButCannotCreateRecord() async throws {
        let response = jsonData("""
        {
          "status": "plan",
          "plan": {
            "name": "Sentry Mode",
            "trigger": { "type": "ios.bluetooth.disconnected", "device": "Tesla Model Y", "params": {} },
            "steps": [ { "type": "tesla.sentry_mode.toggle" } ],
            "missing": [],
            "answers": {}
          },
          "validation": { "stage": "capability", "ok": false, "issues": [ { "code": "missing_permission", "path": "ios.bluetooth.disconnected", "message": "Internal ios.bluetooth.disconnected" } ] },
          "conversation": {}
        }
        """)
        let registry = try makeRegistry()
        let permissions = MockPermissionService(granted: [], autoGrant: false)
        let repo = InMemoryAutomationRepository()
        let machine = BuilderMachine(
            registry: registry,
            planner: HTTPBackedPlanner(
                transport: FakeTransport(responses: [PlanHTTPResult(statusCode: 422, body: response)]),
                permissions: permissions
            ),
            permissions: permissions,
            setup: MockSetupService(),
            shortcutsHandoff: MockShortcutsHandoff(),
            repository: repo,
            device: DeviceContext(osVersion: 26, hasCarPlay: false)
        )
        await machine.open()
        machine.setText("Arabadan inince Sentry Mode'u aç")
        await machine.submit()
        guard case .validationBlocked(let draft, let explanations) = machine.step else {
            return XCTFail("422 draft'ı görünür bloke durumuna taşımalı")
        }
        XCTAssertEqual(draft.trigger.type, "ios.bluetooth.disconnected")
        XCTAssertFalse(explanations.joined().contains("ios.bluetooth.disconnected"), "Teknik ID UI'a sızmamalı")
        await machine.create()
        let saved = await repo.list()
        XCTAssertTrue(saved.isEmpty, "422 sonrası create() kayıt açmamalı")
    }

    func test422ExplainsDistinctCapabilityAndSafetyBlocksWithoutTechnicalIds() async throws {
        let response = jsonData("""
        {
          "status": "plan",
          "plan": {
            "name": "Engellenen plan",
            "trigger": { "type": "ios.battery.falls_below", "params": { "threshold": 20 } },
            "steps": [ { "type": "ios.notification.unverified" } ],
            "missing": [],
            "answers": {}
          },
          "validation": { "stage": "capability", "ok": false, "issues": [
            { "code": "unknown_capability", "path": "steps[0]", "message": "Internal ios.notification.unverified" },
            { "code": "unconfirmed_risky_action", "path": "steps[0]", "message": "Internal ios.notification.unverified" },
            { "code": "unknown_capability", "path": "steps[0]", "message": "Repeated internal issue" }
          ] },
          "conversation": {}
        }
        """)
        let registry = try makeRegistry()
        let permissions = MockPermissionService(granted: [], autoGrant: false)
        let repo = InMemoryAutomationRepository()
        let machine = BuilderMachine(
            registry: registry,
            planner: HTTPBackedPlanner(
                transport: FakeTransport(responses: [PlanHTTPResult(statusCode: 422, body: response)]),
                permissions: permissions
            ),
            permissions: permissions,
            setup: MockSetupService(),
            shortcutsHandoff: MockShortcutsHandoff(),
            repository: repo,
            device: DeviceContext(osVersion: 26, hasCarPlay: nil)
        )

        await machine.open()
        machine.setText("P0 engel testi")
        await machine.submit()
        guard case .validationBlocked(let draft, let explanations) = machine.step else {
            return XCTFail("422 taslakla birlikte bloke ekranına gitmeli")
        }
        XCTAssertEqual(draft.trigger.type, "ios.battery.falls_below")
        XCTAssertEqual(explanations.count, 2, "Aynı açıklama ekranda tekrarlanmamalı")
        XCTAssertTrue(explanations[0].contains("doğrulanmış bir iPhone kurulum yolu yok"))
        XCTAssertTrue(explanations[1].contains("açık kullanıcı onayı"))
        XCTAssertFalse(explanations.joined().contains("ios."))
        await machine.create()
        let saved = await repo.list()
        XCTAssertTrue(saved.isEmpty)
    }

    func testNetworkTimeout_hasDistinctType() async throws {
        let transport = FakeTransport(throwing: URLError(.timedOut))
        let planner = HTTPBackedPlanner(transport: transport, permissions: MockPermissionService(granted: ["bluetooth", "tesla_account"]))

        let result = await planner.plan(text: "x", existingDraft: nil)
        XCTAssertEqual(result, .notUnderstood)
        let lastError = await planner.lastError
        guard case .requestTimedOut = lastError else {
            return XCTFail("requestTimedOut bekleniyordu, gelen: \(String(describing: lastError))")
        }
    }

    func testServerFailureIsNotNetworkTimeoutOrUnreachable() async {
        let planner = HTTPBackedPlanner(transport: FakeTransport(responses: [PlanHTTPResult(statusCode: 503, body: Data("{}".utf8))]), permissions: MockPermissionService())
        _ = await planner.plan(text: "x", existingDraft: nil)
        let error = await planner.lastError
        XCTAssertEqual(error, .serverUnavailable(status: 503))
    }

    func testConnectionFailureIsNotTimeout() async {
        let planner = HTTPBackedPlanner(transport: FakeTransport(throwing: URLError(.cannotConnectToHost)), permissions: MockPermissionService())
        _ = await planner.plan(text: "x", existingDraft: nil)
        let error = await planner.lastError
        guard case .plannerUnreachable = error else { return XCTFail("connection failure must remain distinct") }
    }

    // MARK: - Mimari değişmez: capability id hardcode edilmemiş

    func testNoCapabilityIdHardcoded() throws {
        let registry = try makeRegistry()
        let ids = registry.capabilities.map(\.id)
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HTTPBackedPlannerTests.swift -> AutomationCoreTests/
            .deletingLastPathComponent() // AutomationCoreTests/ -> Tests/
            .deletingLastPathComponent() // Tests/ -> ios-bridge/
            .appendingPathComponent("Sources/AutomationCore/Platform")
        for file in ["HTTPBackedPlanner.swift", "PlanHTTPTransport.swift", "PlannerError.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            let hits = ids.filter { source.contains($0) }
            XCTAssertEqual(hits, [], "\(file) içinde hardcode capability id bulundu")
        }
    }
}
