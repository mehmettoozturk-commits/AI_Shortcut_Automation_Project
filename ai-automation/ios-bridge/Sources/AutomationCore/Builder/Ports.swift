// Port'lar (protocol'ler) — src/builder/ports.ts'in Swift karşılığı.
//
// UI mimarisi değişmeden gerçek NLU/native entegrasyonlar mock'ların
// yerine geçebilsin diye protocol olarak tanımlandı. Phase 3B'de
// `SetupService`'in gerçek implementasyonu Shortcuts handoff'unu
// yapacak (bkz. Platform/ShortcutsHandoff.swift).

import Foundation

public enum PlannerResult: Sendable, Equatable {
    case plan(DraftAutomationPlan)
    /// Backend planı anladı fakat validation zinciri kurulumu engelledi.
    /// Taslak kullanıcıya gösterilir; bu durum create() yoluna geçmez.
    case validationBlocked(DraftAutomationPlan, issues: [PlanValidationIssue])
    /// docs/ux.md §7.2 — AI hiçbir niyet çıkaramadı
    case notUnderstood
}

public struct PlanValidationIssue: Sendable, Equatable {
    public let code: String
    public let path: String?
    public let message: String

    public init(code: String, path: String?, message: String) {
        self.code = code
        self.path = path
        self.message = message
    }
}

public protocol Planner: Sendable {
    /// Clear conversation before starting a new automation attempt.
    func resetConversation() async
    /// - Parameter existingDraft: Revizyon durumunda korunan mevcut
    ///   taslak (§7.1). Verilmişse planner planı SIFIRDAN üretmek
    ///   yerine revize etmelidir.
    func plan(text: String, existingDraft: DraftAutomationPlan?) async -> PlannerResult

    /// Phase 5B P0 — conversation isolation. YENİ bir deneme başlarken
    /// (`BuilderMachine.open`) ve akıştan çıkışta (`BuilderMachine.close`)
    /// çağrılır; terk edilmiş bir denemenin konuşma bağlamının bir
    /// sonrakine sızmasını engeller. Senkron sözleşme; actor tabanlı
    /// planner'lar thread-safe bir kutu (ConversationBox) veya dahili kilit
    /// ile `nonisolated` olarak karşılar.
    func resetConversation()
}

public protocol PermissionService: Sendable {
    func grantedPermissions() async -> [String]
    /// İhtiyaç anında izin ister (docs/ux.md §3.5 / MASTER_SPEC §20)
    func request(_ permission: String) async -> Bool
}

/// `prepare()`'ın sonucu — Phase 3C-2. Kurulum paketini HAZIRLAR; kurmaz.
/// Gerçek kurulum kullanıcı onayı gerektirir (bkz.
/// BuilderMachine.handOffToShortcuts). `.noTemplateAvailable`, "Apple'dan
/// cevap gelmedi" gibi belirsiz bir durum DEĞİL — bizim GERÇEKTEN
/// bildiğimiz bir eksiklik (bu eylem için henüz bir şablon yok);
/// `setup_failed`'ı yalnızca böyle bilinen nedenler tetikleyebilir.
public enum PrepareResult: Sendable, Equatable {
    case ready(handoffURL: URL, suggestedName: String)
    case noTemplateAvailable(reason: String)
}

public protocol SetupService: Sendable {
    func prepare(_ plan: DraftAutomationPlan) async -> PrepareResult
}

public enum AutomationStorageState: Sendable, Equatable {
    case ready, readError, corrupt
}

/// Token belongs to one repository instance and changes on every successful
/// row mutation, including pause/resume ABA. It is not the saved plan version.
public struct AutomationRecordSnapshot: Sendable {
    public let record: Automation
    public let mutationToken: UUID

    public init(record: Automation, mutationToken: UUID) {
        self.record = record
        self.mutationToken = mutationToken
    }
}

public protocol AutomationRepository: Sendable {
    func list() async -> [Automation]
    func storageState() async -> AutomationStorageState
    @discardableResult func save(_ automation: Automation) async -> Bool
    func snapshot(_ id: String) async -> AutomationRecordSnapshot?
    /// Atomic compare+persist on the repository actor. nil means insert only;
    /// a token means replace that exact unchanged row only. No fallback upsert.
    func compareAndSave(_ automation: Automation, expected: UUID?) async -> UUID?
    func setActive(_ id: String, active: Bool) async -> Bool
    /// Deletes only the app's local record; never a Shortcuts artifact.
    func deleteLocalRecord(_ id: String) async -> Bool
}
