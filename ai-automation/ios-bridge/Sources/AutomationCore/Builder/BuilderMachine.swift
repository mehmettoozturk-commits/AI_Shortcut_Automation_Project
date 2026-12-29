// Builder Flow state machine — src/builder/machine.ts'in Swift portu.
//
// TS tarafındaki testlerin karşılığı burada da geçerli olmalı;
// AutomationCoreTests/BuilderMachineTests.swift bu davranışları XCTest
// ile ifade eder (Mac'te swift build/swift test ile doğrulandı, bkz.
// docs/ios-bridge.md §0). Kritik değişmez (Phase 3B Test 2 sonrası
// güncellendi, 2026-09-19):
//
//   `userAssistedImport` akışında installed/success durumlarına
//   yalnızca İKİ GERÇEK kullanıcı doğrulamasıyla girilebilir —
//   confirmShortcutAdded() ("Ekledim") VE confirmTriggerLinked()
//   ("Bağladım"), bu sırayla. Hiçbir ara adım (create/prepareHandoff/
//   handOffToShortcuts) otomasyonu kendiliğinden kaydetmez.
//   `guided_manual` akışında tek onay yeterlidir (confirmGuidedSetupDone).

import Foundation
import Combine

@MainActor
public final class BuilderMachine: ObservableObject {
    @Published public private(set) var step: BuilderStep = .idle {
        didSet { clearBatteryAnswerValidation() }
    }
    // Presentation only. No effect on draft validity, permissions or setup.
    @Published public private(set) var batteryAnswerValidationMessage: String?
    public func clearBatteryAnswerValidation() {
        if batteryAnswerValidationMessage != nil { batteryAnswerValidationMessage = nil }
    }
    @Published public private(set) var plannerFailure: PlannerError?
    private var planningGeneration = UUID()
    private var activePlanning: UUID?
    @discardableResult private func invalidatePlanning() -> UUID {
        let superseding = activePlanning != nil
        planningGeneration = UUID(); activePlanning = nil
        if superseding, let http = planner as? HTTPBackedPlanner { http.invalidateInFlightRequest() }
        return planningGeneration
    }
    @Published public private(set) var persistenceMessage: String?

    private let registry: CapabilityRegistry
    private let planner: Planner
    private let permissions: PermissionService
    private let setup: SetupService
    private let shortcutsHandoff: ShortcutsHandoff
    private let repository: AutomationRepository
    private let activityStore: AutomationActivityStore?
    private let platform: Platform
    private let device: DeviceContext
    private let now: () -> Date
    private let idGenerator: () -> String

    /// `prepareHandoff()`'ta çözülen, `handOffToShortcuts()`'ta açılacak
    /// URL. `BuilderStep`'in PUBLIC şeklini değiştirmemek için (TS ile
    /// yapısal paralelliği bozmamak — TS'de gerçek bir handoff URL'i
    /// kavramı yok) bilerek private tutuluyor.
    private var pendingHandoff: (url: URL, suggestedName: String)?

    /// Phase 3C-3: `create()`'te bir kez üretilir, akış boyunca AYNI
    /// kayda güncelleme (upsert) yapmak için taşınır — `pendingHandoff`
    /// ile aynı patern, `BuilderStep`'in şeklini bozmamak için private.
    private var currentAutomationId: String?
    private var currentMutationToken: UUID?
    private var currentCreatedAt: Date?
    private var revisionSource: (id: String, version: Int)?

    // Setup work owns one immutable attempt until its asynchronous worker
    // drains. Closing/reopening invalidates publication, not the in-flight
    // worker; another setup must not race its persistent record.
    private enum SetupStage: Equatable {
        case idle, capturing, understanding, blocked, unsupported, missing
        case preview, setup, importReady, waiting, linking, failed, installed, success
    }
    private struct SetupAttempt {
        let token: UUID
        let generation: UUID
        let recordID: String?
        let targetID: String?
        let stage: SetupStage
    }
    private var activeSetup: SetupAttempt?
    private var flowTransition: UUID?
    private var revisionTransitionTarget: String?

    private var setupStage: SetupStage {
        switch step {
        case .idle: return .idle
        case .capturing: return .capturing
        case .understanding: return .understanding
        case .validationBlocked: return .blocked
        case .unsupported: return .unsupported
        case .missingInfo: return .missing
        case .previewConfirm: return .preview
        case .setup: return .setup
        case .userAssistedImport: return .importReady
        case .waitingForUser: return .waiting
        case .linkingTrigger: return .linking
        case .setupFailed: return .failed
        case .installed: return .installed
        case .success: return .success
        }
    }

    private func beginSetup(targetID: String? = nil) -> SetupAttempt? {
        guard activeSetup == nil, flowTransition == nil else { return nil }
        let attempt = SetupAttempt(token: UUID(), generation: planningGeneration,
            recordID: currentAutomationId, targetID: targetID ?? currentAutomationId,
            stage: setupStage)
        activeSetup = attempt
        return attempt
    }

    private func owns(_ attempt: SetupAttempt) -> Bool {
        activeSetup?.token == attempt.token &&
        planningGeneration == attempt.generation &&
        currentAutomationId == attempt.recordID &&
        setupStage == attempt.stage && flowTransition == nil
    }

    private func finishSetup(_ attempt: SetupAttempt) {
        if activeSetup?.token == attempt.token { activeSetup = nil }
    }

    /// A user-owned detail mutation revokes the matching setup's UI/external
    /// handoff authority immediately, before the repository operation awaits.
    /// The repository token is retained so stale writes still fail closed.
    public func invalidateSetupForRecord(_ id: String) {
        guard activeSetup?.targetID == id || currentAutomationId == id || revisionTransitionTarget == id else { return }
        invalidatePlanning()
        pendingHandoff = nil
    }

    public init(
        registry: CapabilityRegistry,
        planner: Planner,
        permissions: PermissionService,
        setup: SetupService,
        shortcutsHandoff: ShortcutsHandoff,
        repository: AutomationRepository,
        activityStore: AutomationActivityStore? = nil,
        platform: Platform = .ios,
        device: DeviceContext,
        now: @escaping () -> Date = Date.init,
        idGenerator: @escaping () -> String = { "auto-" + UUID().uuidString.prefix(8) }
    ) {
        self.registry = registry
        self.planner = planner
        self.permissions = permissions
        self.setup = setup
        self.shortcutsHandoff = shortcutsHandoff
        self.repository = repository
        self.activityStore = activityStore
        self.platform = platform
        self.device = device
        self.now = now
        self.idGenerator = idGenerator
    }

    // MARK: - idle <-> capturing

    public func open(prefillText: String = "") async {
        let ticket = invalidatePlanning()
        flowTransition = ticket
        revisionTransitionTarget = nil
        defer { if flowTransition == ticket { flowTransition = nil } }
        persistenceMessage = nil
        plannerFailure = nil
        currentAutomationId = nil
        currentMutationToken = nil
        currentCreatedAt = nil
        revisionSource = nil
        pendingHandoff = nil
        await planner.resetConversation()
        guard planningGeneration == ticket else { return }
        step = .capturing(text: prefillText, draft: nil, notUnderstood: false)
    }

    /// Editing an installed record starts a new plan/setup attempt; the old
    /// record and any Shortcuts artifact remain untouched.
    public func openRevision(of id: String) async -> Bool {
        let ticket = invalidatePlanning()
        flowTransition = ticket
        revisionTransitionTarget = id
        defer {
            if flowTransition == ticket {
                flowTransition = nil
                revisionTransitionTarget = nil
            }
        }
        guard let original = await repository.list().first(where: { $0.id == id }),
              original.installStatus == .installed, planningGeneration == ticket else { return false }
        currentAutomationId = nil
        currentMutationToken = nil
        currentCreatedAt = nil
        pendingHandoff = nil
        revisionSource = (original.id, original.version)
        plannerFailure = nil
        await planner.resetConversation()
        guard planningGeneration == ticket else { return false }
        let draft = DraftAutomationPlan(name: original.name, trigger: original.trigger, steps: original.workflow)
        step = .capturing(text: "", draft: draft, notUnderstood: false)
        return true
    }

    /// ✕ — akıştan tamamen çıkış. `create()`'ten beri bir `pendingUser`
    /// kaydı oluştuysa SİLİNMEZ (kullanıcı yarım kalan girişimini
    /// Otomasyonlarım listesinde dürüstçe görebilmeli) — yalnızca akışın
    /// kendi bağlantısı (`currentAutomationId`) sıfırlanır ki bir
    /// sonraki `create()` YENİ bir kayıt üretsin.
    public func close() async {
        let ticket = invalidatePlanning()
        flowTransition = ticket
        revisionTransitionTarget = nil
        defer { if flowTransition == ticket { flowTransition = nil } }
        persistenceMessage = nil
        plannerFailure = nil
        currentAutomationId = nil
        currentMutationToken = nil
        currentCreatedAt = nil
        revisionSource = nil
        pendingHandoff = nil
        await planner.resetConversation()
        guard planningGeneration == ticket else { return }
        step = .idle
    }

    public func setText(_ text: String) {
        guard flowTransition == nil, case .capturing(let previous, let draft, _) = step else { return }
        if previous != text { invalidatePlanning() }
        step = .capturing(text: text, draft: draft, notUnderstood: false)
    }

    // MARK: - capturing -> understanding | unsupported

    public func submit() async {
        guard flowTransition == nil, case .capturing(let text, let existingDraft, _) = step,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }

        let ticket = invalidatePlanning()
        activePlanning = ticket
        defer { if activePlanning == ticket { activePlanning = nil } }
        plannerFailure = nil
        // No network, capability IDs, setup or draft for this exact unsupported
        // first-turn request. Revisions and all other requests keep the planner.
        if existingDraft == nil, ManualNetworkSetupGuidance.matches(text) {
            plannerFailure = .manualNetworkSetupRequired
            step = .capturing(text: text, draft: nil, notUnderstood: true)
            return
        }
        let result = await planner.plan(text: text, existingDraft: existingDraft)
        guard planningGeneration == ticket else { return }
        if case .notUnderstood = result, let httpPlanner = planner as? HTTPBackedPlanner {
            let error = await httpPlanner.lastError
            guard planningGeneration == ticket else { return }
            plannerFailure = error
        }

        let draft: DraftAutomationPlan
        switch result {
        case .plan(let validDraft):
            draft = validDraft
        case .validationBlocked(let blockedDraft, let issues):
            var seenExplanations = Set<String>()
            let explanations = issues.map { safeValidationExplanation(for: $0) }
                .filter { seenExplanations.insert($0).inserted }
            step = .validationBlocked(
                draft: blockedDraft,
                explanations: explanations
            )
            return
        case .notUnderstood:
            step = .capturing(text: text, draft: existingDraft, notUnderstood: true)
            return
        }

        if findUnknownCapability(draft) != nil {
            step = .unsupported(
                draft: draft, message: "Bunu şu anda otomatik olarak yapamıyorum.",
                alternatives: [], manualSteps: nil
            )
            return
        }

        if let unavailable = findUnavailableCapability(draft) {
            step = .unsupported(
                draft: draft,
                message: "Bunu doğrudan otomatik olarak kuramıyorum: \(trimTrailingDot(unavailable.description)) iPhone Shortcuts entegrasyonunda bulunmuyor.",
                alternatives: alternatives(for: unavailable),
                manualSteps: unavailable.fallbackSteps
            )
            return
        }

        step = .understanding(draft: draft)
    }

    /// ✎ Değiştir — taslak korunarak capturing'e döner (§7.1).
    public func revise() {
        let draft: DraftAutomationPlan?
        switch step {
        case .understanding(let d), .validationBlocked(let d, _): draft = d
        case .unsupported(let d, _, _, _): draft = d
        default: return
        }
        invalidatePlanning()
        step = .capturing(text: "", draft: draft, notUnderstood: false)
    }

    // MARK: - understanding -> missing_info | preview

    public func confirmUnderstanding() async {
        guard case .understanding(let draft) = step else { return }
        await advance(after: draft)
    }

    public func answerMissingInfo(_ answer: String) async {
        guard case .missingInfo(let draft, let question) = step else { return }
        var updated = draft
        // The HTTP clarification response carries an unresolved typed plan;
        // this screen handles answers locally, not via backend clarification.
        // A battery answer must resolve the actual trigger parameter before
        // preview/setup. Merely filling `answers` leaves an invalid trigger.
        if question.id == "battery_level" {
            guard question.kind == .trigger,
                  draft.trigger.type == "ios.battery.falls_below" else { return }
            guard let level = Self.batteryAnswerLevel(answer) else {
                batteryAnswerValidationMessage = "0–100 arasında bir tam sayı gir."
                return
            }
            clearBatteryAnswerValidation()
            var params = updated.trigger.params ?? [:]
            params["level"] = AnyCodable(level)
            updated.trigger.params = params
        }
        updated.answers[question.id] = answer
        if question.kind == .deviceOrPerson {
            updated.trigger.device = answer
            if question.id == "vehicle" {
                var params = updated.trigger.params ?? [:]
                params["vehicle"] = AnyCodable(answer)
                updated.trigger.params = params
            }
        }
        await advance(after: updated)
    }

    /// Same bounded decimal percentage semantics as backend clarification,
    /// deliberately ASCII digits/ordinary spaces only. Never accept an
    /// ambiguous phrase, Unicode lookalike, decimal, sign or control text.
    private static func batteryAnswerLevel(_ answer: String) -> Int? {
        let spaces = CharacterSet(charactersIn: " ")
        var digits = answer.trimmingCharacters(in: spaces)
        if digits.hasPrefix("%") {
            digits = String(digits.dropFirst()).trimmingCharacters(in: spaces)
        } else if digits.lowercased().hasPrefix("yüzde ") {
            digits = String(digits.dropFirst(5)).trimmingCharacters(in: spaces)
        }
        let bytes = digits.utf8
        guard (1...3).contains(bytes.count), bytes.allSatisfy({ (48...57).contains($0) }),
              let level = Int(digits), (0...100).contains(level) else { return nil }
        return level
    }

    /// "Şimdilik geç" — yalnızca opsiyonel sorularda (§7.4).
    public func skipMissingInfo() async {
        guard case .missingInfo(let draft, let question) = step, question.optional,
              question.id != "battery_level" else { return }
        var updated = draft
        updated.answers[question.id] = ""
        await advance(after: updated)
    }

    /// A backend clarification's `answers` is untrusted until it agrees
    /// with the actual battery trigger. Correctly typed complete plans keep
    /// their explicit preview/create path; contradictory preanswers reopen
    /// the existing question, never synthesize a level from backend text.
    private static func batteryDraftForSetup(_ supplied: DraftAutomationPlan) -> DraftAutomationPlan? {
        guard supplied.trigger.type == "ios.battery.falls_below" else { return supplied }
        guard let condition = supplied.trigger.params?["condition"]?.value as? String,
              condition == "below" || condition == "above" else { return nil }
        let level: Int?
        if let value = supplied.trigger.params?["level"]?.value, type(of: value) == Int.self,
           let number = value as? Int, (0...100).contains(number) {
            level = number
        } else if let value = supplied.trigger.params?["level"]?.value, type(of: value) == Double.self,
                  let number = value as? Double, number.isFinite,
                  (0...100).contains(number), number.rounded() == number {
            level = Int(number)
        } else { level = nil }

        let questions = supplied.missing.indices.filter { supplied.missing[$0].id == "battery_level" }
        guard questions.count <= 1 else { return nil }
        if let index = questions.first {
            guard supplied.missing[index].kind == .trigger else { return nil }
            var draft = supplied
            draft.missing[index].optional = false
            let answered = supplied.answers["battery_level"].flatMap(batteryAnswerLevel)
            if level == nil || answered != level {
                draft.answers.removeValue(forKey: "battery_level")
                // Do not carry stale typed values into the reopened question.
                draft.trigger.params?.removeValue(forKey: "level")
            }
            return draft
        }
        // A malformed plan without a recoverable question must fail closed.
        guard let level else { return nil }
        if let answer = supplied.answers["battery_level"], batteryAnswerLevel(answer) != level { return nil }
        return supplied
    }

    private static func invalidBatteryDraft(_ draft: DraftAutomationPlan) -> BuilderStep {
        .validationBlocked(draft: draft, explanations: ["Pil yüzdesi veya koşulu eksik ya da geçersiz. Planı düzeltmeden kurulum yapma."])
    }

    private func advance(after suppliedDraft: DraftAutomationPlan) async {
        guard let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }
        guard let draft = Self.batteryDraftForSetup(suppliedDraft) else {
            step = Self.invalidBatteryDraft(suppliedDraft)
            return
        }
        if let question = Self.nextMissingInfoQuestion(draft) {
            step = .missingInfo(draft: draft, question: question)
            return
        }
        let missingPermissions = await computeMissingPermissions(draft)
        guard owns(attempt) else { return }
        step = .previewConfirm(draft: draft, missingPermissions: missingPermissions, disclosures: disclosures(for: draft))
    }

    /// docs/ux.md §7.4 öncelik sırası: tetikleyici -> cihaz/kişi ->
    /// eylem detayı -> opsiyonel; her seferinde tek soru.
    static func nextMissingInfoQuestion(_ draft: DraftAutomationPlan) -> MissingInfoField? {
        let unanswered = draft.missing.filter { draft.answers[$0.id] == nil }
        let ordered = unanswered.sorted { a, b in
            let pa = MissingInfoKind.allCases.firstIndex(of: a.kind) ?? 99
            let pb = MissingInfoKind.allCases.firstIndex(of: b.kind) ?? 99
            return pa < pb
        }
        return ordered.first
    }

    // MARK: - preview -> setup

    /// Düzenle — son eksik bilgi sorusuna, yoksa understanding'e döner.
    public func edit() {
        guard case .previewConfirm(let draft, _, _) = step else { return }
        invalidatePlanning()
        let answered = draft.missing.filter { draft.answers[$0.id] != nil }
        if let last = answered.last {
            var reopened = draft
            reopened.answers.removeValue(forKey: last.id)
            step = .missingInfo(draft: reopened, question: last)
            return
        }
        step = .understanding(draft: draft)
    }

    /// "Otomasyonu Oluştur" — docs/ux.md §2: bu tıklama, DSL'deki
    /// ask_confirmation adımının ve Safety Validator'ın aradığı
    /// kullanıcı onayının gerçek dünya karşılığıdır. Kurulum YAPMAZ;
    /// yalnızca kurulum paketini hazırlar.
    ///
    /// Phase 3C-3: burada `installStatus: .pendingUser` ile ERKEN bir
    /// kayıt oluşturulur — yarım kalan/başarısız bir girişim de
    /// Otomasyonlarım listesinde dürüstçe görünsün diye (Test 8). Bu
    /// kaydın id'si (`currentAutomationId`) akış boyunca taşınır;
    /// sonraki her geçiş AYNI kaydı GÜNCELLER (upsert).
    public func create() async {
        guard case .previewConfirm(let suppliedDraft, _, _) = step,
              activeSetup == nil, flowTransition == nil else { return }
        guard let draft = Self.batteryDraftForSetup(suppliedDraft) else {
            step = Self.invalidBatteryDraft(suppliedDraft)
            return
        }
        if draft.trigger.type == "ios.battery.falls_below",
           let question = Self.nextMissingInfoQuestion(draft) {
            step = .missingInfo(draft: draft, question: question)
            return
        }
        let id = currentAutomationId ?? idGenerator()
        currentAutomationId = id
        currentCreatedAt = currentCreatedAt ?? now()
        guard let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }

        let missing = await computeMissingPermissions(draft)
        guard owns(attempt) else { return }
        for permission in missing {
            guard owns(attempt) else { return }
            let granted = await permissions.request(permission)
            guard owns(attempt) else { return }
            if !granted {
                let stillMissing = await computeMissingPermissions(draft)
                guard owns(attempt) else { return }
                step = .previewConfirm(draft: draft, missingPermissions: stillMissing, disclosures: disclosures(for: draft))
                return
            }
        }
        let stillMissing = await computeMissingPermissions(draft)
        guard owns(attempt) else { return }
        guard stillMissing.isEmpty else {
            step = .previewConfirm(draft: draft, missingPermissions: stillMissing, disclosures: disclosures(for: draft))
            return
        }
        let setupKind = resolveSetupKind(draft)
        let pending = buildAutomation(draft, setup: setupKind, installStatus: .pendingUser, id: id, progress: .setup)
        guard await saveRequired(pending, attempt: attempt), owns(attempt) else { return }
        let exists = await repository.list().contains(where: { $0.id == id })
        guard owns(attempt) else { return }
        if exists {
            await recordActivity(.automationCreated, source: .appObserved, for: pending, eventId: "created-\(id)", attempt: attempt)
            guard owns(attempt) else { return }
            if pending.sourceAutomationId != nil {
                await recordActivity(.revisionCreated, source: .appObserved, for: pending, eventId: "revision-\(id)", attempt: attempt)
                guard owns(attempt) else { return }
            }
        }
        step = .setup(draft: draft, setup: setupKind)
    }

    /// Opens an existing pending record. No planner call, new ID, or implicit
    /// Shortcuts installation occurs; old records without a checkpoint start
    /// at the safe setup entrance.
    public func resumePending(_ id: String) async -> Bool {
        guard activeSetup == nil, flowTransition == nil else { return false }
        invalidatePlanning()
        guard let attempt = beginSetup(targetID: id) else { return false }
        defer { finishSetup(attempt) }
        let storage = await repository.storageState()
        guard owns(attempt) else { return false }
        guard storage == .ready else {
            persistenceMessage = "Otomasyon kayıtları okunamıyor. Veri korunuyor; kurtarma gerekiyor."
            return false
        }
        let snapshot = await repository.snapshot(id)
        guard owns(attempt), let snapshot else { return false }
        let automation = snapshot.record
        guard automation.id == id, automation.userId == AccountState.localAutomationOwnerID,
              automation.installStatus == .pendingUser, automation.status == .active else { return false }
        let draft = DraftAutomationPlan(name: automation.name, trigger: automation.trigger, steps: automation.workflow)
        let resolved = resolveSetupKind(draft)
        let setupKind: SetupKind
        if automation.requiresGuidedSetup {
            if case .guidedManual = resolved {
                setupKind = resolved
            } else {
                setupKind = .guidedManual(steps: ["Kestirmeler'deki mevcut kurulumu kontrol et."])
            }
        } else {
            setupKind = .userAssistedImport
        }
        await planner.resetConversation()
        guard owns(attempt) else { return false }
        let nextStep: BuilderStep
        var nextHandoff: (url: URL, suggestedName: String)?
        switch automation.setupProgress ?? .setup {
        case .setup:
            nextStep = .setup(draft: draft, setup: setupKind)
        case .importReady:
            let prepared = await setup.prepare(draft)
            guard owns(attempt) else { return false }
            switch prepared {
            case .ready(let url, let suggestedName):
                nextHandoff = (url, suggestedName)
                nextStep = .userAssistedImport(draft: draft, setup: setupKind)
            case .noTemplateAvailable(let reason):
                nextStep = .setupFailed(draft: draft, setup: setupKind, reason: reason)
            }
        case .waitingForUser:
            nextStep = .waitingForUser(draft: draft, setup: setupKind)
        case .linkingTrigger:
            nextStep = .linkingTrigger(draft: draft, setup: setupKind, steps: triggerLinkingSteps(draft))
        }
        // Refuse a stale resumed UI after any observed mutation. A subsequent
        // setup transition additionally requires this exact token in the
        // repository's atomic compare+save, not a separate reread.
        let latest = await repository.snapshot(id)
        guard owns(attempt), automation.id == attempt.targetID,
              latest?.mutationToken == snapshot.mutationToken else { return false }
        persistenceMessage = nil
        currentAutomationId = automation.id
        currentMutationToken = snapshot.mutationToken
        currentCreatedAt = automation.createdAt
        revisionSource = automation.sourceAutomationId.map { ($0, max(1, automation.version - 1)) }
        pendingHandoff = nextHandoff
        step = nextStep
        return true
    }

    /// Phase 3C-3: `.noTemplateAvailable` durumunda kayıt `failed`
    /// OLARAK GÜNCELLENMEZ, `pendingUser` kalır (create()'te zaten öyle
    /// kaydedilmişti) — bu bir veri/içerik eksikliği, kesin bir
    /// başarısızlık değil (bkz. docs/capabilities.md açık iş #7).
    public func prepareHandoff() async {
        guard case .setup(let draft, let setupKind) = step,
              currentAutomationId != nil, let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }
        let prepared = await setup.prepare(draft)
        guard owns(attempt) else { return }
        switch prepared {
        case .noTemplateAvailable(let reason):
            pendingHandoff = nil
            step = .setupFailed(draft: draft, setup: setupKind, reason: reason)
        case .ready(let url, let suggestedName):
            guard await savePending(draft, setup: setupKind, progress: .importReady, attempt: attempt),
                  owns(attempt) else { return }
            pendingHandoff = (url, suggestedName)
            step = .userAssistedImport(draft: draft, setup: setupKind)
        }
    }

    /// "Kestirmelere Ekle" — Phase 3C-2: artık GERÇEKTEN bir URL açar
    /// (`shortcutsHandoff.open`). Apple bize sonucu bildirmez (Phase 3B
    /// Test 7) — `open()`'ın dönüşü yalnızca "OS bu URL'i işleyebildi
    /// mi" sorusuna cevaptır. `false` GERÇEKTEN bildiğimiz bir hata
    /// (örn. Shortcuts kurulu değil) olduğu için `setup_failed`
    /// meşrudur; `true` ise kullanıcının ne yaptığını HÂLÂ bilmiyoruz —
    /// bu yüzden BURADAN İTİBAREN DE OTOMATİK İLERLEME YOKTUR,
    /// `waiting_for_user` yine kullanıcıya sormak zorunda.
    public func handOffToShortcuts() async {
        guard case .userAssistedImport(let draft, let setupKind) = step,
              let handoff = pendingHandoff, let id = currentAutomationId,
              let attempt = beginSetup()
        else { return }
        defer { finishSetup(attempt) }
        // Persist before opening another app. Once committed, an uncertain
        // handoff is not implicitly replayed, even if this view is closed.
        guard await savePending(draft, setup: setupKind, progress: .waitingForUser, attempt: attempt),
              owns(attempt) else { return }
        pendingHandoff = nil
        let opened = await shortcutsHandoff.open(handoff.url)
        guard owns(attempt) else { return }
        guard opened else {
            let failed = buildAutomation(draft, setup: setupKind, installStatus: .failed, id: id)
            let failureRecorded = await saveRequired(failed, attempt: attempt)
            guard owns(attempt) else { return }
            // The URL was consumed at the committed pre-dispatch checkpoint.
            // A known false open is still a failure even when its status
            // cannot be saved; never restore the old handoff or its checkpoint.
            let reason = failureRecorded
                ? "Kestirmeler uygulaması açılamadı."
                : "Kestirmeler uygulaması açılamadı. Başarısızlık durumu kaydedilemedi; önce kayıt sorununu giderip tekrar dene."
            step = .setupFailed(draft: draft, setup: setupKind, reason: reason)
            return
        }
        let automation = await repository.list().first(where: { $0.id == id })
        guard owns(attempt) else { return }
        if let automation {
            await recordActivity(.setupHandoffOpened, source: .appObserved, for: automation, attempt: attempt)
            guard owns(attempt) else { return }
        }
        step = .waitingForUser(draft: draft, setup: setupKind)
    }

    /// Kullanıcı "Ekledim" dedi — kestirme Shortcuts kütüphanesinde.
    /// Phase 3B Test 2 (gerçek cihaz): bu, otomasyon tetikleyicisinin
    /// BAĞLANDIĞI anlamına GELMEZ — o programatik değil. Bu yüzden
    /// `installed`'a değil `linkingTrigger`'a geçilir.
    public func confirmShortcutAdded() async {
        guard case .waitingForUser(let draft, let setupKind) = step,
              currentAutomationId != nil, let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }
        guard await savePending(draft, setup: setupKind, progress: .linkingTrigger, attempt: attempt),
              owns(attempt) else { return }
        step = .linkingTrigger(draft: draft, setup: setupKind, steps: triggerLinkingSteps(draft))
    }

    /// Kullanıcı "Bağladım" dedi — otomasyon tetikleyicisini Shortcuts'ın
    /// Otomasyon sekmesinde elle bağladığını doğruladı.
    /// `userAssistedImport` akışında `installed`'a girmenin TEK yolu
    /// budur (bkz. `confirmGuidedSetupDone` — guided_manual için ayrı,
    /// tek adımlı yol).
    public func confirmTriggerLinked() async {
        guard case .linkingTrigger(let draft, let setupKind, _) = step,
              let id = currentAutomationId, let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }
        let automation = buildAutomation(draft, setup: setupKind, installStatus: .installed, id: id)
        guard await saveRequired(automation, attempt: attempt), owns(attempt) else { return }
        await recordActivity(.setupUserConfirmed, source: .userReported, for: automation, eventId: "confirmed-\(id)", attempt: attempt)
        guard owns(attempt) else { return }
        step = .installed(automation: automation)
    }

    /// guided_manual akışı: Shortcuts'ta native karşılığı yok, kullanıcı
    /// otomasyonun TAMAMINI (tetikleyici dahil) zaten elle kurdu — ayrı
    /// bir `linkingTrigger` adımına gerek yok, tek onay yeterli.
    public func confirmGuidedSetupDone() async {
        guard case .setup(let draft, let setupKind) = step, isGuidedManual(setupKind),
              let id = currentAutomationId, let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }
        let automation = buildAutomation(draft, setup: setupKind, installStatus: .installed, id: id)
        guard await saveRequired(automation, attempt: attempt), owns(attempt) else { return }
        await recordActivity(.setupUserConfirmed, source: .userReported, for: automation, eventId: "confirmed-\(id)", attempt: attempt)
        guard owns(attempt) else { return }
        step = .installed(automation: automation)
    }

    /// Kullanıcı kurulamadığını/bağlayamadığını bildirdi (GERÇEKTEN
    /// BİLİNEN bir başarısızlık — "Apple'dan cevap gelmedi" ile
    /// KARIŞTIRILMAMALI). Phase 3C-3: `create()`'teki `pendingUser`
    /// kaydı burada `failed` olarak güncellenir — sahte başarı
    /// üretilmez, ama girişim de sessizce kaybolmaz (Test 8).
    public func reportInstallFailed(reason: String = "Kestirme kurulamadı.") async {
        let draft: DraftAutomationPlan
        let setupKind: SetupKind
        switch step {
        case .waitingForUser(let d, let s), .userAssistedImport(let d, let s):
            draft = d; setupKind = s
        case .linkingTrigger(let d, let s, _):
            draft = d; setupKind = s
        default: return
        }
        guard let id = currentAutomationId, let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }
        let failed = buildAutomation(draft, setup: setupKind, installStatus: .failed, id: id)
        guard await saveRequired(failed, attempt: attempt), owns(attempt) else { return }
        step = .setupFailed(draft: draft, setup: setupKind, reason: reason)
    }

    /// setup_failed -> tekrar dene (hazırlık aşamasına döner). Kayıt
    /// varsa yeniden denendiği için `pendingUser`'a döner (bir önceki
    /// `failed` durum kalıcı değil, yeniden deneme aktif bir girişimdir).
    public func retrySetup() async {
        guard case .setupFailed(let draft, let setupKind, _) = step,
              let id = currentAutomationId, let attempt = beginSetup() else { return }
        defer { finishSetup(attempt) }
        let pending = buildAutomation(draft, setup: setupKind, installStatus: .pendingUser, id: id, progress: .setup)
        guard await saveRequired(pending, attempt: attempt), owns(attempt) else { return }
        pendingHandoff = nil
        step = .setup(draft: draft, setup: setupKind)
    }

    public func showSuccess() {
        guard case .installed(let automation) = step else { return }
        step = .success(automation: automation)
    }

    /// Desteklenmeyen eylem yerine önerilen alternatifi seçer; plan
    /// revize edilir, understanding'e döner (§7.3).
    public func chooseAlternative(_ capabilityId: String) {
        guard case .unsupported(let draft, _, _, _) = step,
              let cap = registry.find(capabilityId), cap.availableInShortcuts == .yes
        else { return }
        let updated = replaceActions(draft, with: capabilityId)
        step = .understanding(draft: updated)
    }

    // MARK: - helpers

    private func isGuidedManual(_ s: SetupKind) -> Bool {
        if case .guidedManual = s { return true }
        return false
    }

    private func actionCapabilityIds(_ draft: DraftAutomationPlan) -> [String] {
        flattenSteps(draft.steps).compactMap { step in
            switch step {
            case .askConfirmation, .conditional: return nil
            case .action(let type, _): return type
            }
        }
    }

    private func findUnknownCapability(_ draft: DraftAutomationPlan) -> String? {
        if registry.find(draft.trigger.type) == nil { return draft.trigger.type }
        for id in actionCapabilityIds(draft) where registry.find(id) == nil { return id }
        return nil
    }

    private func findUnavailableCapability(_ draft: DraftAutomationPlan) -> Capability? {
        actionCapabilityIds(draft)
            .compactMap { registry.find($0) }
            .first { $0.availableInShortcuts != .yes }
    }

    private func alternatives(for unavailable: Capability) -> [UnsupportedAlternative] {
        registry.supportedAlternatives(for: unavailable.id)
            .map { UnsupportedAlternative(id: $0.id, description: $0.description) }
    }

    private func replaceActions(_ draft: DraftAutomationPlan, with capabilityId: String) -> DraftAutomationPlan {
        func swap(_ steps: [WorkflowStepDTO]) -> [WorkflowStepDTO] {
            steps.map { step in
                switch step {
                case .askConfirmation: return step
                case .conditional(let cond, let then, let elseSteps):
                    return .conditional(condition: cond, then: swap(then), else: swap(elseSteps))
                case .action: return .action(type: capabilityId, params: nil)
                }
            }
        }
        var updated = draft
        updated.steps = swap(draft.steps)
        if let cap = registry.find(capabilityId) {
            updated.name = trimTrailingDot(cap.description)
        }
        return updated
    }

    private func requiredPermissions(_ draft: DraftAutomationPlan) -> [String] {
        var perms = Set<String>()
        for id in [draft.trigger.type] + actionCapabilityIds(draft) {
            if let cap = registry.find(id) { perms.formUnion(cap.runtimePermissions ?? []) }
        }
        return Array(perms)
    }

    private func computeMissingPermissions(_ draft: DraftAutomationPlan) async -> [String] {
        let granted = Set(await permissions.grantedPermissions())
        return requiredPermissions(draft).filter { !granted.contains($0) }
    }

    private func safeValidationExplanation(for issue: PlanValidationIssue) -> String {
        switch issue.code {
        case "missing_permission":
            let action = issue.path.flatMap { registry.find($0)?.displayDescription }
            if let action {
                return "\(trimTrailingDot(action)) için Kestirmeler veya ilgili uygulamadaki izin/kurulumu kontrol etmen gerekiyor."
            }
            return "Bu otomasyon için Kestirmeler veya ilgili uygulamadaki izin/kurulumu kontrol etmen gerekiyor."
        case "unknown_capability", "wrong_capability_kind", "platform_mismatch":
            return "Bu tetikleyici veya işlem için doğrulanmış bir iPhone kurulum yolu yok. Başka bir işlem seçerek yeniden deneyebilirsin."
        case "missing_required_parameter", "invalid_parameter_value":
            return "Bu işlem için gereken bilgi eksik veya geçersiz. İsteğine somut ayrıntı ekleyerek yeniden deneyebilirsin."
        case "unconfirmed_risky_action":
            return "Bu işlem açık kullanıcı onayı olmadan güvenle kurulamaz. Önceden onay isteyen bir adım ekleyerek isteğini değiştir."
        default:
            // Backend mesajları iç capability ID'leri veya teknik ayrıntılar
            // içerebilir; doğrudan son kullanıcı arayüzüne taşınmaz.
            return "Bu plan doğrulama kontrolünden geçmedi; değiştirip yeniden deneyebilirsin."
        }
    }

    private func disclosures(for draft: DraftAutomationPlan) -> [String] {
        var out: [String] = []
        if let cap = registry.find(draft.trigger.type) {
            out += CapabilityResolver.disclosures(for: cap, device: device)
        }
        for id in [draft.trigger.type] + actionCapabilityIds(draft) {
            guard let cap = registry.find(id) else { continue }
            for requirement in cap.setupRequirements {
                out.append(Self.setupRequirementDisclosure(requirement))
            }
        }
        // docs/capabilities.md §1.2: programatik kurulum doğrulanmadı.
        out.append("iPhone güvenlik nedeniyle son kurulumu senin onaylamanı istiyor.")
        // Sırayı koruyarak tekilleştir (NSOrderedSet yerine elle, daha
        // az riskli bir yol).
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private static func setupRequirementDisclosure(_ requirement: String) -> String {
        switch requirement {
        case "bluetooth":
            return "Bluetooth tetikleyicisini Kestirmeler'de cihazını seçerek bağlaman gerekiyor; bu uygulama bağlantıyı doğrulayamaz."
        case "notifications":
            return "Bildirim eyleminin Kestirmeler içinde çalıştığını kurulumdan sonra kontrol etmen gerekiyor."
        case "location_always":
            return "Konum tetikleyicisinin Kestirmeler içindeki izin ve ayarlarını sen tamamlamalısın."
        case "tesla_account":
            return "Tesla uygulamasındaki hesap, araç ve Kestirmeler eylemi kurulumunu sen doğrulamalısın."
        default:
            return "Bu otomasyonun ilgili uygulamadaki ek kurulumunu sen tamamlamalısın."
        }
    }

    /// Kurulum yöntemi YALNIZCA registry'den okunur. "automatic" asla
    /// üretilmez (CapabilityRegistry zaten böyle bir satırı reddeder).
    private func resolveSetupKind(_ draft: DraftAutomationPlan) -> SetupKind {
        for id in actionCapabilityIds(draft) {
            if let cap = registry.find(id), cap.installMethod == .guidedManual {
                return .guidedManual(steps: cap.fallbackSteps ?? [cap.fallbackMethod ?? ""])
            }
        }
        return .userAssistedImport
    }

    /// Otomasyon tetikleyicisini Shortcuts'ın Otomasyon sekmesinde elle
    /// bağlamak için adımlar. Registry'den (Phase 3B'de gerçek cihazda
    /// kaydedilen akış) türetilir. Doğrulanmış adım yoksa genel/
    /// doğrulanmamış bir patern kullanılır — tek doğrulanmış örnek şu an
    /// `ios.bluetooth.disconnected` (Test 2).
    func triggerLinkingSteps(_ draft: DraftAutomationPlan) -> [String] {
        if draft.trigger.type == "ios.battery.falls_below" {
            let summary = registry.triggerDescription(draft.trigger)
            guard let condition = draft.trigger.params?["condition"]?.value as? String,
                  ["below", "above"].contains(condition), !summary.contains("netleştir") else {
                return ["Pil yüzdesi veya koşulu eksik ya da geçersiz. Planı düzeltmeden kurulum yapma."]
            }
            if condition == "above" {
                return [
                    "Plandaki koşul: \(summary).",
                    "Kestirmeler'de Pil Seviyesi için Üstüne Çıkarsa seçeneği cihazında varsa plandaki yüzdeyi seç.",
                    "Bu yöndeki kurulum cihazında doğrulanmadı. Seçenek yoksa veya bağlayamadıysan Bağladım'a basma.",
                ]
            }
            if device.osVersion < 27 {
                return [
                    "Kestirmeler'de Otomasyon bölümünü aç. Sağ üstten + ile yeni otomasyon oluştur, Pil Seviyesi seçeneğini bul.",
                    "Plandaki yüzdeyi ve Altına Düşerse koşulunu seç; Bildirimi Göster kestirmesine bağla.",
                    "Seçenek cihazında yoksa veya bağlayamadıysan Bağladım'a basma.",
                ]
            }
            return [
                "Kestirmeler'de eklediğin Bildirimi Göster kestirmesine uzun basıp Düzenle'yi aç.",
                "Düzenle > Otomasyon > Pil Seviyesi yolundan plandaki yüzdeyi ve Altına Düşerse koşulunu seç.",
                "Otomasyon listesinde kaydı gördükten sonra yalnız gerçekten bağladıysan Bağladım'a bas.",
            ]
        }
        return registry.find(draft.trigger.type)?.triggerLinkingSteps ?? [
            "Kestirmeler uygulamasını aç, Otomasyon sekmesine geç",
            "Sağ üstten + ile yeni otomasyon oluştur, uygun tetikleyiciyi seç",
            "Eylem olarak az önce eklediğin kestirmeyi seç (yeniden kurmana gerek yok)",
        ]
    }

    /// Phase 3C-3: `id` artık parametre — akış boyunca aynı otomasyon
    /// kaydını GÜNCELLEMEK (upsert) için, her çağrıda yeni bir id
    /// üretilmiyor.
    private func buildAutomation(
        _ draft: DraftAutomationPlan, setup: SetupKind, installStatus: InstallStatus, id: String,
        progress: SetupProgress? = nil
    ) -> Automation {
        let timestamp = now()
        return Automation(
            id: id,
            userId: AccountState.localAutomationOwnerID,
            name: draft.name,
            platform: platform,
            status: .active,
            trigger: draft.trigger,
            workflow: draft.steps,
            version: (revisionSource?.version ?? 0) + 1,
            createdAt: currentCreatedAt ?? timestamp,
            updatedAt: timestamp,
            requiresGuidedSetup: isGuidedManual(setup),
            installStatus: installStatus,
            setupProgress: progress,
            sourceAutomationId: revisionSource?.id
        )
    }

    private func savePending(_ draft: DraftAutomationPlan, setup: SetupKind, progress: SetupProgress,
                             attempt: SetupAttempt) async -> Bool {
        guard owns(attempt), let id = attempt.targetID else { return false }
        return await saveRequired(buildAutomation(draft, setup: setup, installStatus: .pendingUser, id: id, progress: progress), attempt: attempt)
    }

    private func saveRequired(_ automation: Automation, attempt: SetupAttempt) async -> Bool {
        guard owns(attempt), automation.id == attempt.targetID,
              automation.userId == AccountState.localAutomationOwnerID else { return false }
        let expected = currentMutationToken
        let committed = await repository.compareAndSave(automation, expected: expected)
        guard owns(attempt) else { return false }
        guard let committed else {
            let state = await repository.storageState()
            guard owns(attempt) else { return false }
            persistenceMessage = state == .ready
                ? "Kayıt değişmiş veya kaydedilememiş olabilir. Kuruluma devam etmeden önce kaydı kontrol et."
                : "Otomasyon kayıtları okunamıyor. Veri korunuyor; kurtarma yapılmadan kayıt değiştirilemez."
            return false
        }
        currentMutationToken = committed
        persistenceMessage = nil
        return true
    }

    private func recordActivity(
        _ type: ActivityEventType, source: ActivitySource, for automation: Automation,
        eventId: String = UUID().uuidString, attempt: SetupAttempt
    ) async {
        guard owns(attempt), automation.id == attempt.targetID,
              automation.userId == AccountState.localAutomationOwnerID,
              let activityStore else { return }
        let event = AutomationActivity(
            eventId: eventId,
            automationId: automation.sourceAutomationId ?? automation.id,
            revisionId: automation.id,
            eventType: type,
            source: source,
            timestamp: now()
        )
        _ = await activityStore.append(event)
    }
}

private func trimTrailingDot(_ s: String) -> String {
    s.hasSuffix(".") ? String(s.dropLast()) : s
}
