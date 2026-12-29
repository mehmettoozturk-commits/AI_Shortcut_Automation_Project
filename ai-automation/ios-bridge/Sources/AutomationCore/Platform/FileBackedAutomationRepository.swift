// Gerçek AutomationRepository — Phase 3C-3.
//
// Repository'nin TEK görevi kalıcılık (persistence) — native Shortcuts
// kodu burada YOK (bu SetupService/ShortcutsHandoff'un işi, bkz.
// Platform/TemplateBackedSetupService.swift, Platform/ShortcutsHandoff.swift).
// Bu ayrım bilinçli: Repository → persistence, SetupService → Shortcuts.
// İleride bir Android portu gerekirse bu sınır aynı kalır.
//
// Basit bir JSON dosyası olarak saklanır (UserDefaults/CoreData/SwiftData
// değil) — Codable zaten var, minimum OS sürümü yükseltmesi gerekmiyor
// (SwiftData iOS 17+ ister, bu paket iOS 16'yı hedefliyor), ve test
// edilebilirliği kolay: farklı bir `fileURL` enjekte ederek "uygulama
// kapat/aç" senaryosu iki ayrı repository örneğiyle simüle edilebilir.

import Foundation

public actor FileBackedAutomationRepository: AutomationRepository {
    private let fileURL: URL
    private var cache: [Automation]?
    private var failure: AutomationStorageState?
    // Instance-local mutation tokens need no on-disk schema migration. A
    // different actor/process is not a supported concurrent writer.
    private var mutationTokens: [String: UUID] = [:]

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/<bundleId>/automations.json` gibi
    /// makul bir varsayılan konum için kolaylık kurucusu.
    public init(directory: URL, filename: String = "automations.json") {
        self.fileURL = directory.appendingPathComponent(filename)
    }

    public func list() async -> [Automation] {
        load() ?? []
    }

    public func storageState() async -> AutomationStorageState {
        _ = load()
        return failure ?? .ready
    }

    @discardableResult public func save(_ automation: Automation) async -> Bool {
        guard let items = load() else { return false }
        return write(automation, in: items)
    }

    public func snapshot(_ id: String) async -> AutomationRecordSnapshot? {
        guard let items = load() else { return nil }
        let matches = items.filter { $0.id == id }
        guard matches.count == 1, let record = matches.first else { return nil }
        let token = mutationTokens[id] ?? UUID()
        mutationTokens[id] = token
        return AutomationRecordSnapshot(record: record, mutationToken: token)
    }

    public func compareAndSave(_ automation: Automation, expected: UUID?) async -> UUID? {
        guard let items = load() else { return nil }
        let matches = items.filter { $0.id == automation.id }
        if let expected {
            guard matches.count == 1, mutationTokens[automation.id] == expected else { return nil }
        } else {
            guard matches.isEmpty else { return nil }
        }
        // No await between comparison and the existing synchronous atomic
        // write. Return a fresh token only when persistence succeeds.
        guard write(automation, in: items) else { return nil }
        return mutationTokens[automation.id]
    }

    private func write(_ automation: Automation, in previous: [Automation]) -> Bool {
        var items = previous
        if let idx = items.firstIndex(where: { $0.id == automation.id }) {
            items[idx] = automation
        } else {
            items.insert(automation, at: 0)
        }
        guard persist(items) else { return false }
        mutationTokens[automation.id] = UUID()
        return true
    }

    public func setActive(_ id: String, active: Bool) async -> Bool {
        guard var items = load() else { return false }
        guard items.contains(where: { $0.id == id }) else { return false }
        items = items.map { automation in
            guard automation.id == id else { return automation }
            var copy = automation
            copy.status = active ? .active : .paused
            return copy
        }
        guard persist(items) else { return false }
        mutationTokens[id] = UUID()
        return true
    }

    public func deleteLocalRecord(_ id: String) async -> Bool {
        guard let items = load(), items.contains(where: { $0.id == id }) else { return false }
        guard persist(items.filter { $0.id != id }) else { return false }
        mutationTokens.removeValue(forKey: id)
        return true
    }

    // MARK: - dosya G/Ç

    private func load() -> [Automation]? {
        guard failure == nil else { return nil }
        if let cache { return cache }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            let cocoa = error as NSError
            if cocoa.domain == NSCocoaErrorDomain && cocoa.code == NSFileReadNoSuchFileError {
                cache = []
                return []
            }
            failure = .readError
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([Automation].self, from: data) else {
            failure = .corrupt
            return nil
        }
        cache = decoded
        return decoded
    }

    private func persist(_ items: [Automation]) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(items)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            cache = items
            return true
        } catch {
            return false
        }
    }
}
