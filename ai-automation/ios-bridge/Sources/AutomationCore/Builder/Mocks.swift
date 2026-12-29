// Mock'lar — src/builder/mocks.ts'in Swift karşılığı.
//
// ⚠️ BUNLAR MOCK'TUR. Gerçek NLU, gerçek izin sistemi veya gerçek
// Shortcuts kurulumu yapmazlar. Phase 3B'de bu implementasyonların
// yerini gerçek Apple API çağıran türler alacak; port'lar (Ports.swift)
// değişmeyeceği için BuilderMachine ve olası SwiftUI View'lar dokunulmadan
// kalır.

import Foundation

public actor InMemoryAutomationRepository: AutomationRepository {
    private var items: [Automation]
    private var mutationTokens: [String: UUID] = [:]

    public init(seed: [Automation] = []) {
        self.items = seed
    }

    public func list() async -> [Automation] { items }
    public func storageState() async -> AutomationStorageState { .ready }

    /// Phase 3C-3: gerçek bir UPSERT — aynı `id` ile tekrar save()
    /// çağrısı kaydı GÜNCELLER, çoğaltmaz. `BuilderMachine` artık
    /// `create()`'te erken bir kayıt oluşturup aynı id'yi akış boyunca
    /// güncellediği için bu düzeltme zorunlu hale geldi.
    @discardableResult public func save(_ automation: Automation) async -> Bool {
        write(automation)
        return true
    }

    public func snapshot(_ id: String) async -> AutomationRecordSnapshot? {
        let matches = items.filter { $0.id == id }
        guard matches.count == 1, let record = matches.first else { return nil }
        let token = mutationTokens[id] ?? UUID()
        mutationTokens[id] = token
        return AutomationRecordSnapshot(record: record, mutationToken: token)
    }

    public func compareAndSave(_ automation: Automation, expected: UUID?) async -> UUID? {
        let matches = items.filter { $0.id == automation.id }
        if let expected {
            guard matches.count == 1, mutationTokens[automation.id] == expected else { return nil }
        } else {
            guard matches.isEmpty else { return nil }
        }
        write(automation)
        return mutationTokens[automation.id]
    }

    private func write(_ automation: Automation) {
        if let idx = items.firstIndex(where: { $0.id == automation.id }) {
            items[idx] = automation
        } else {
            items.insert(automation, at: 0)
        }
        mutationTokens[automation.id] = UUID()
    }

    public func setActive(_ id: String, active: Bool) async -> Bool {
        guard items.contains(where: { $0.id == id }) else { return false }
        items = items.map { a in
            guard a.id == id else { return a }
            var copy = a
            copy.status = active ? .active : .paused
            return copy
        }
        mutationTokens[id] = UUID()
        return true
    }

    public func deleteLocalRecord(_ id: String) async -> Bool {
        guard items.contains(where: { $0.id == id }) else { return false }
        items.removeAll { $0.id == id }
        mutationTokens.removeValue(forKey: id)
        return true
    }
}

public actor MockPermissionService: PermissionService {
    private var granted: Set<String>
    private let autoGrant: Bool

    public init(granted: [String] = [], autoGrant: Bool = true) {
        self.granted = Set(granted)
        self.autoGrant = autoGrant
    }

    public func grantedPermissions() async -> [String] { Array(granted) }

    public func request(_ permission: String) async -> Bool {
        guard autoGrant else { return false }
        granted.insert(permission)
        return true
    }
}

public actor MockSetupService: SetupService {
    private let result: PrepareResult
    public init(succeeds: Bool = true) {
        self.result = succeeds
            ? .ready(handoffURL: URL(string: "https://example.com/mock-shortcut-template")!, suggestedName: "Mock Kestirme")
            : .noTemplateAvailable(reason: "Mock: kasıtlı başarısızlık")
    }
    public func prepare(_ plan: DraftAutomationPlan) async -> PrepareResult { result }
}

/// MOCK planner — gerçek Intent/Entity Extraction (Phase 2, TS
/// tarafında zaten var) burada PORTLANMADI. Phase 3B'de ya bu NLU
/// backend'e bir ağ çağrısıyla bağlanır ya da (daha olası) Builder
/// akışı TS tarafında kalıp Swift yalnızca native adaptörü üstlenir —
/// bu açık bir mimari karardır, bkz. docs/ios-bridge.md "Açık işler" #2.
public actor MockPlanner: Planner {
    public func resetConversation() async {}
    private let registry: CapabilityRegistry

    public init(registry: CapabilityRegistry) {
        self.registry = registry
    }

    public func plan(text: String, existingDraft: DraftAutomationPlan?) async -> PlannerResult {
        let t = text.lowercased()
        guard t.contains("sentry") || t.contains("kamera") else { return .notUnderstood }

        let isSentry = t.contains("sentry")
        let actionSemantic = isSentry ? "vehicle_sentry_mode" : "vehicle_camera"
        guard let actionCap = registry.bySemantic(actionSemantic, kind: .action).first,
              let triggerCap = registry.bySemantic("vehicle_departure", kind: .trigger).first
        else { return .notUnderstood }

        let question = isSentry ? "Sentry Mode'u açmak ister misin?" : "Kamerayı açmak ister misin?"
        let steps: [WorkflowStepDTO] = [
            .askConfirmation(message: question),
            .conditional(condition: "answer == yes", then: [.action(type: actionCap.id, params: nil)], else: []),
        ]

        let hasVehicle = t.contains("model y") || t.contains("model 3")
        let missing: [MissingInfoField] = hasVehicle ? [] : [
            MissingInfoField(
                id: "vehicle", kind: .deviceOrPerson,
                question: "Hangi Tesla'yı kullanalım?",
                options: ["Model Y", "Model 3", "Model S", "Model X"]
            ),
        ]

        let draft = DraftAutomationPlan(
            name: trimTrailingDotPublic(actionCap.description),
            trigger: TriggerDTO(type: triggerCap.id, device: hasVehicle ? "Tesla Model Y" : nil),
            steps: steps,
            missing: missing
        )
        return .plan(draft)
    }

    /// MockPlanner hiçbir konuşma bağlamı TUTMAZ — no-op (Phase 5B P0 sözleşmesi).
    public nonisolated func resetConversation() {}
}

private func trimTrailingDotPublic(_ s: String) -> String {
    s.hasSuffix(".") ? String(s.dropLast()) : s
}
