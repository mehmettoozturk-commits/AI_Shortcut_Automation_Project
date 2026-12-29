import XCTest
@testable import AutomationCore

// All delays are explicit actor continuations; no OS permissions, URLs or
// external services are used.
private actor DelayGate {
    private var pending: CheckedContinuation<Void, Never>?
    func pause() async {
        await withCheckedContinuation { continuation in
            pending = continuation
        }
    }
    func waitUntilPaused() async -> Bool {
        for _ in 0..<1000 {
            if pending != nil { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }
    func release() {
        let current = pending
        pending = nil
        current?.resume()
    }
}

private actor DelayedHandoff: ShortcutsHandoff {
    let gate = DelayGate()
    private(set) var calls = 0
    func open(_ url: URL) async -> Bool {
        calls += 1
        if calls == 1 { await gate.pause() }
        return true
    }
}

private actor DelayedRepository: AutomationRepository {
    let gate = DelayGate()
    private let base = InMemoryAutomationRepository()
    private var shouldPause = false
    private var pauseAfterCompare = false
    func pauseNextSave() { shouldPause = true }
    func pauseAfterNextCompare() { pauseAfterCompare = true }
    func list() async -> [Automation] { await base.list() }
    func storageState() async -> AutomationStorageState { .ready }
    func save(_ automation: Automation) async -> Bool {
        if shouldPause {
            shouldPause = false
            await gate.pause()
        }
        return await base.save(automation)
    }
    func snapshot(_ id: String) async -> AutomationRecordSnapshot? { await base.snapshot(id) }
    func compareAndSave(_ automation: Automation, expected: UUID?) async -> UUID? {
        if shouldPause {
            shouldPause = false
            await gate.pause()
        }
        let result = await base.compareAndSave(automation, expected: expected)
        if pauseAfterCompare {
            pauseAfterCompare = false
            await gate.pause()
        }
        return result
    }
    func setActive(_ id: String, active: Bool) async -> Bool {
        await base.setActive(id, active: active)
    }
    func deleteLocalRecord(_ id: String) async -> Bool { await base.deleteLocalRecord(id) }
}

private actor DelayedPermissions: PermissionService {
    let gate = DelayGate()
    private var granted: Set<String> = []
    private(set) var calls = 0
    func grantedPermissions() async -> [String] { Array(granted) }
    func request(_ permission: String) async -> Bool {
        calls += 1
        if calls == 1 { await gate.pause() }
        granted.insert(permission)
        return true
    }
}

private actor DelayedSetup: SetupService {
    let gate = DelayGate()
    private let result: PrepareResult
    init(result: PrepareResult = .noTemplateAvailable(reason: "Synthetic unavailable")) {
        self.result = result
    }
    func prepare(_ plan: DraftAutomationPlan) async -> PrepareResult {
        await gate.pause()
        return result
    }
}

@MainActor
final class SetupAttemptOwnershipTests: XCTestCase {
    private func make(repository: AutomationRepository = InMemoryAutomationRepository(),
                      permissions: PermissionService = MockPermissionService(granted: ["bluetooth", "tesla_account"]),
                      setup: SetupService = MockSetupService(),
                      handoff: ShortcutsHandoff, runtimePermissionFixture: Bool = false) throws -> BuilderMachine {
        var registry = try CapabilityRegistry.loadFromBundle()
        if runtimePermissionFixture {
            var capabilities = registry.capabilities
            let index = try XCTUnwrap(capabilities.firstIndex { $0.id == "tesla.sentry_mode.toggle" })
            capabilities[index].runtimePermissions = ["fixture_permission", "fixture_permission_2"]
            registry = try CapabilityRegistry(capabilities: capabilities)
        }
        return BuilderMachine(registry: registry, planner: MockPlanner(registry: registry),
            permissions: permissions, setup: setup, shortcutsHandoff: handoff,
            repository: repository, device: DeviceContext(osVersion: 26, hasCarPlay: false))
    }

    private func preview(_ machine: BuilderMachine) async {
        await machine.open()
        machine.setText("Arabadan inince Tesla Model Y Sentry Mode'u aç")
        await machine.submit()
        await machine.confirmUnderstanding()
    }

    private func importReady(_ machine: BuilderMachine) async {
        await preview(machine)
        await machine.create()
        await machine.prepareHandoff()
    }

    private func assertNewCapture(_ machine: BuilderMachine, file: StaticString = #filePath, line: UInt = #line) {
        guard case .capturing(let text, _, _) = machine.step else {
            return XCTFail("New capture was replaced by stale setup", file: file, line: line)
        }
        XCTAssertEqual(text, "new fixture", file: file, line: line)
    }

    func testDuplicateTapDoesNotOpenHandoffTwice() async throws {
        let handoff = DelayedHandoff()
        let machine = try make(handoff: handoff)
        await importReady(machine)
        let first = Task { await machine.handOffToShortcuts() }
        guard await handoff.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        await machine.handOffToShortcuts()
        let calls = await handoff.calls
        await handoff.gate.release()
        await first.value
        XCTAssertEqual(calls, 1)
        guard case .waitingForUser = machine.step else { return XCTFail("OS open is not installation") }
    }

    func testClosedAndReopenedBeforeHandoffResultCannotResurrectOldFlow() async throws {
        let handoff = DelayedHandoff()
        let machine = try make(handoff: handoff)
        await importReady(machine)
        let old = Task { await machine.handOffToShortcuts() }
        guard await handoff.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        await machine.close()
        await machine.open(prefillText: "new fixture")
        await handoff.gate.release()
        await old.value
        assertNewCapture(machine)
    }

    func testClosedBeforePersistedHandoffReturnsNeverOpensURL() async throws {
        let repository = DelayedRepository()
        let handoff = MockShortcutsHandoff()
        let machine = try make(repository: repository, handoff: handoff)
        await importReady(machine)
        await repository.pauseNextSave()
        let old = Task { await machine.handOffToShortcuts() }
        guard await repository.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        await machine.close()
        await machine.open(prefillText: "new fixture")
        await repository.gate.release()
        await old.value
        let calls = await handoff.openedURLs
        XCTAssertTrue(calls.isEmpty)
        assertNewCapture(machine)
    }

    func testDelayedPermissionDoesNotCreateAfterCloseAndReopen() async throws {
        let repository = InMemoryAutomationRepository()
        let permissions = DelayedPermissions()
        let machine = try make(repository: repository, permissions: permissions, handoff: MockShortcutsHandoff(), runtimePermissionFixture: true)
        await preview(machine)
        let old = Task { await machine.create() }
        guard await permissions.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        await machine.close()
        await machine.open(prefillText: "new fixture")
        await permissions.gate.release()
        await old.value
        let records = await repository.list()
        let calls = await permissions.calls
        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(calls, 1)
        assertNewCapture(machine)
    }

    func testDelayedTemplateCannotPrepareOldPlanAfterClose() async throws {
        let setup = DelayedSetup()
        let machine = try make(setup: setup, handoff: MockShortcutsHandoff())
        await preview(machine)
        await machine.create()
        let old = Task { await machine.prepareHandoff() }
        guard await setup.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        await machine.close()
        await machine.open(prefillText: "new fixture")
        await setup.gate.release()
        await old.value
        assertNewCapture(machine)
    }
    private func seedImportReady(_ repository: AutomationRepository) async throws -> Automation {
        let original = try make(repository: repository, handoff: MockShortcutsHandoff())
        await importReady(original)
        let records = await repository.list()
        return try XCTUnwrap(records.first)
    }

    func testPauseDuringDelayedResumeCannotPublishOrReactivateRecord() async throws {
        let repo = InMemoryAutomationRepository()
        let record = try await seedImportReady(repo)
        let setup = DelayedSetup(result: .ready(handoffURL: URL(string: "https://example.invalid/fixture")!, suggestedName: "Fixture"))
        let handoff = MockShortcutsHandoff()
        let machine = try make(repository: repo, setup: setup, handoff: handoff)
        let attempt = Task { await machine.resumePending(record.id) }
        guard await setup.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        let paused = await repo.setActive(record.id, active: false)
        XCTAssertTrue(paused)
        await setup.gate.release()
        let resumed = await attempt.value
        XCTAssertFalse(resumed)
        await machine.handOffToShortcuts()
        let calls = await handoff.openedURLs
        let records = await repo.list()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(records.first?.status, .paused)
    }

    func testDeleteDuringDelayedResumeCannotResurrectRecord() async throws {
        let repo = InMemoryAutomationRepository()
        let record = try await seedImportReady(repo)
        let setup = DelayedSetup(result: .ready(handoffURL: URL(string: "https://example.invalid/fixture")!, suggestedName: "Fixture"))
        let handoff = MockShortcutsHandoff()
        let machine = try make(repository: repo, setup: setup, handoff: handoff)
        let attempt = Task { await machine.resumePending(record.id) }
        guard await setup.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        let deleted = await repo.deleteLocalRecord(record.id)
        XCTAssertTrue(deleted)
        await setup.gate.release()
        let resumed = await attempt.value
        XCTAssertFalse(resumed)
        await machine.handOffToShortcuts()
        let calls = await handoff.openedURLs
        let records = await repo.list()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(records.isEmpty)
    }

    func testPauseAfterResumeBeforeHandoffCannotReactivatePersistedRow() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = FileBackedAutomationRepository(directory: folder)
        let record = try await seedImportReady(repo)
        let handoff = MockShortcutsHandoff()
        let machine = try make(repository: repo, handoff: handoff)
        let resumed = await machine.resumePending(record.id)
        XCTAssertTrue(resumed)
        let paused = await repo.setActive(record.id, active: false)
        XCTAssertTrue(paused)
        await machine.handOffToShortcuts()
        let calls = await handoff.openedURLs
        let fresh = FileBackedAutomationRepository(directory: folder)
        let records = await fresh.list()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(records.first?.status, .paused)
        XCTAssertEqual(records.first?.setupProgress, .importReady)
    }

    func testPauseThenResumeABAInvalidatesEarlierSetupAttempt() async throws {
        let repo = InMemoryAutomationRepository()
        let record = try await seedImportReady(repo)
        let handoff = MockShortcutsHandoff()
        let machine = try make(repository: repo, handoff: handoff)
        let resumed = await machine.resumePending(record.id)
        XCTAssertTrue(resumed)
        let paused = await repo.setActive(record.id, active: false)
        let activated = await repo.setActive(record.id, active: true)
        XCTAssertTrue(paused && activated)
        await machine.handOffToShortcuts()
        let calls = await handoff.openedURLs
        let records = await repo.list()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(records.first?.setupProgress, .importReady)
    }

    func testDetailMutationAfterCommittedCheckpointRevokesHandoffBeforeDispatch() async throws {
        let repo = DelayedRepository()
        let record = try await seedImportReady(repo)
        let handoff = MockShortcutsHandoff()
        let machine = try make(repository: repo, handoff: handoff)
        let resumed = await machine.resumePending(record.id)
        XCTAssertTrue(resumed)
        await repo.pauseAfterNextCompare()
        let old = Task { await machine.handOffToShortcuts() }
        guard await repo.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        // Same synchronous invalidation used by the production detail view
        // before pause/delete awaits repository I/O.
        machine.invalidateSetupForRecord(record.id)
        let paused = await repo.setActive(record.id, active: false)
        XCTAssertTrue(paused)
        await repo.gate.release()
        await old.value
        let calls = await handoff.openedURLs
        let records = await repo.list()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(records.first?.status, .paused)
        XCTAssertEqual(records.first?.setupProgress, .waitingForUser) // committed; not dispatched
    }

    func testFileRepositoryCompareInsertAndDeleteReinsertInvalidateOldToken() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = FileBackedAutomationRepository(directory: folder)
        let record = try await seedImportReady(repo)
        let snapshot = await repo.snapshot(record.id)
        let token = try XCTUnwrap(snapshot?.mutationToken)
        let duplicateInsert = await repo.compareAndSave(record, expected: nil)
        XCTAssertNil(duplicateInsert)
        let deleted = await repo.deleteLocalRecord(record.id)
        XCTAssertTrue(deleted)
        let reinserted = await repo.compareAndSave(record, expected: nil)
        XCTAssertNotNil(reinserted)
        XCTAssertNotEqual(reinserted, token)
        var changed = record
        changed.setupProgress = .waitingForUser
        let stale = await repo.compareAndSave(changed, expected: token)
        XCTAssertNil(stale)
        let accepted = await repo.compareAndSave(changed, expected: reinserted)
        XCTAssertNotNil(accepted)
        let fresh = FileBackedAutomationRepository(directory: folder)
        let records = await fresh.list()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.setupProgress, .waitingForUser)
    }

}
