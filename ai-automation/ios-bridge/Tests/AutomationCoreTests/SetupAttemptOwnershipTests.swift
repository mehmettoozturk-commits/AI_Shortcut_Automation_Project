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

// The first explicit open returns false after a deterministic pause;
// later explicit attempts may succeed. No system URL is ever opened.
private actor DelayedFalseThenTrueHandoff: ShortcutsHandoff {
    let gate = DelayGate()
    private(set) var calls = 0
    func open(_ url: URL) async -> Bool {
        calls += 1
        if calls == 1 {
            await gate.pause()
            return false
        }
        return true
    }
}

// In-memory activity evidence; no files or native handoff operations.
private actor HandoffActivityFixture: AutomationActivityStore {
    private var events: [AutomationActivity] = []
    func list() async -> [AutomationActivity] { events }
    func append(_ event: AutomationActivity) async -> Bool {
        if !events.contains(where: { $0.eventId == event.eventId }) { events.append(event) }
        return true
    }
}

// Only synthetic in-memory compare-and-save state. Allows a failure
// after the pre-dispatch checkpoint, including an awaited failed write.
private actor HandoffFailureRepository: AutomationRepository {
    let failureGate = DelayGate()
    private let base = InMemoryAutomationRepository()
    private var writable = true
    private var state: AutomationStorageState = .ready
    private var pauseFailedWrite = false
    private(set) var failureSaveAttempts = 0
    func setStorage(writable: Bool, state: AutomationStorageState = .ready) {
        self.writable = writable
        self.state = state
    }
    func pauseNextFailedWrite() { pauseFailedWrite = true }
    func list() async -> [Automation] { await base.list() }
    func storageState() async -> AutomationStorageState { state }
    func save(_ automation: Automation) async -> Bool {
        guard writable else { return false }
        return await base.save(automation)
    }
    func snapshot(_ id: String) async -> AutomationRecordSnapshot? { await base.snapshot(id) }
    func compareAndSave(_ automation: Automation, expected: UUID?) async -> UUID? {
        if automation.installStatus == .failed {
            failureSaveAttempts += 1
            if pauseFailedWrite {
                pauseFailedWrite = false
                await failureGate.pause()
            }
        }
        guard writable else { return nil }
        return await base.compareAndSave(automation, expected: expected)
    }
    func setActive(_ id: String, active: Bool) async -> Bool {
        guard writable else { return false }
        return await base.setActive(id, active: active)
    }
    func deleteLocalRecord(_ id: String) async -> Bool {
        guard writable else { return false }
        return await base.deleteLocalRecord(id)
    }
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
                      handoff: ShortcutsHandoff, runtimePermissionFixture: Bool = false,
                      activityStore: AutomationActivityStore? = nil) throws -> BuilderMachine {
        var registry = try CapabilityRegistry.loadFromBundle()
        if runtimePermissionFixture {
            var capabilities = registry.capabilities
            let index = try XCTUnwrap(capabilities.firstIndex { $0.id == "tesla.sentry_mode.toggle" })
            capabilities[index].runtimePermissions = ["fixture_permission", "fixture_permission_2"]
            registry = try CapabilityRegistry(capabilities: capabilities)
        }
        return BuilderMachine(registry: registry, planner: MockPlanner(registry: registry),
            permissions: permissions, setup: setup, shortcutsHandoff: handoff,
            repository: repository, activityStore: activityStore,
            device: DeviceContext(osVersion: 26, hasCarPlay: false))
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

    func testFalseOpenFailedWriteKeepsCheckpointAndRequiresFreshExplicitRetry() async throws {
        let repository = HandoffFailureRepository()
        let handoff = DelayedFalseThenTrueHandoff()
        let machine = try make(repository: repository, handoff: handoff)
        await importReady(machine)
        let initial = await repository.list()
        let original = try XCTUnwrap(initial.first)
        XCTAssertEqual(original.setupProgress, .importReady)

        let first = Task { await machine.handOffToShortcuts() }
        guard await handoff.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        let checkpoint = await repository.list()
        XCTAssertEqual(checkpoint.first?.id, original.id)
        XCTAssertEqual(checkpoint.first?.installStatus, .pendingUser)
        XCTAssertEqual(checkpoint.first?.setupProgress, .waitingForUser)
        await repository.setStorage(writable: false, state: .readError)
        await handoff.gate.release()
        await first.value

        guard case .setupFailed(_, _, let reason) = machine.step else {
            return XCTFail("Known false open must not leave a dead import-ready button")
        }
        XCTAssertTrue(reason.contains("Kestirmeler uygulaması açılamadı"))
        XCTAssertTrue(reason.contains("kaydedilemedi"))
        let storageWarning = try XCTUnwrap(machine.persistenceMessage)
        XCTAssertTrue(storageWarning.contains("kurtarma"))
        let retained = await repository.list()
        XCTAssertEqual(retained.count, 1)
        XCTAssertEqual(retained.first?.id, original.id)
        XCTAssertEqual(retained.first?.installStatus, .pendingUser)
        XCTAssertEqual(retained.first?.setupProgress, .waitingForUser)

        // Neither stale buttons nor a retry with unavailable storage may
        // open the consumed URL, install anything, or claim user confirmation.
        await machine.confirmShortcutAdded()
        await machine.confirmTriggerLinked()
        await machine.handOffToShortcuts()
        await machine.prepareHandoff()
        await machine.retrySetup()
        guard case .setupFailed = machine.step else { return XCTFail("Blocked retry must stay failed") }
        XCTAssertEqual(machine.persistenceMessage, storageWarning)
        let blocked = await repository.list()
        let blockedCalls = await handoff.calls
        XCTAssertEqual(blocked.first?.setupProgress, .waitingForUser)
        XCTAssertEqual(blockedCalls, 1)

        await repository.setStorage(writable: true)
        await machine.retrySetup()
        guard case .setup = machine.step else { return XCTFail("Explicit recovered retry must enter setup") }
        XCTAssertNil(machine.persistenceMessage)
        let retried = await repository.list()
        XCTAssertEqual(retried.count, 1)
        XCTAssertEqual(retried.first?.id, original.id)
        XCTAssertEqual(retried.first?.createdAt, original.createdAt)
        XCTAssertEqual(retried.first?.installStatus, .pendingUser)
        XCTAssertEqual(retried.first?.setupProgress, .setup)

        await machine.confirmShortcutAdded()
        await machine.confirmTriggerLinked()
        await machine.handOffToShortcuts()
        let unpreparedCalls = await handoff.calls
        XCTAssertEqual(unpreparedCalls, 1)
        await machine.prepareHandoff()
        guard case .userAssistedImport = machine.step else { return XCTFail("Fresh prepare must precede handoff") }
        let preparedCalls = await handoff.calls
        XCTAssertEqual(preparedCalls, 1)
        await machine.handOffToShortcuts()
        guard case .waitingForUser = machine.step else { return XCTFail("Only explicit new handoff can advance") }
        let calls = await handoff.calls
        let final = await repository.list()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(final.count, 1)
        XCTAssertEqual(final.first?.id, original.id)
        XCTAssertEqual(final.first?.installStatus, .pendingUser)
        XCTAssertEqual(final.first?.setupProgress, .waitingForUser)
    }

    func testRejectedOpenFailedWriteReopensUncertainCheckpointWithoutReplayOrClaims() async throws {
        let repository = HandoffFailureRepository()
        let handoff = DelayedFalseThenTrueHandoff()
        let activity = HandoffActivityFixture()
        let machine = try make(repository: repository, handoff: handoff, activityStore: activity)
        await importReady(machine)
        let originalRecords = await repository.list()
        let original = try XCTUnwrap(originalRecords.first)
        let opened = Task { await machine.handOffToShortcuts() }
        guard await handoff.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        let checkpointValue = await repository.snapshot(original.id)
        let checkpoint = try XCTUnwrap(checkpointValue)
        XCTAssertEqual(checkpoint.record.installStatus, .pendingUser)
        XCTAssertEqual(checkpoint.record.setupProgress, .waitingForUser)
        await repository.setStorage(writable: false, state: .readError)
        await handoff.gate.release()
        await opened.value
        guard case .setupFailed = machine.step else { return XCTFail("Known false open must fail") }
        XCTAssertNotNil(machine.persistenceMessage)
        let retained = await repository.snapshot(original.id)
        XCTAssertEqual(retained?.mutationToken, checkpoint.mutationToken)
        XCTAssertEqual(retained?.record.id, original.id)

        await machine.close()
        await repository.setStorage(writable: true)
        let restarted = try make(repository: repository, handoff: handoff, activityStore: activity)
        let resumed = await restarted.resumePending(original.id)
        XCTAssertTrue(resumed)
        guard case .waitingForUser = restarted.step else {
            return XCTFail("Durable uncertain checkpoint requires user confirmation")
        }
        await restarted.handOffToShortcuts()
        await restarted.prepareHandoff()
        await restarted.retrySetup()
        await restarted.confirmTriggerLinked()
        restarted.showSuccess()
        guard case .waitingForUser = restarted.step else {
            return XCTFail("No implicit replay or advancement")
        }
        let unchanged = await repository.snapshot(original.id)
        let unchangedRows = await repository.list()
        let unchangedCalls = await handoff.calls
        let unchangedEvents = await activity.list()
        XCTAssertEqual(unchangedRows.count, 1)
        XCTAssertEqual(unchanged?.record.id, original.id)
        XCTAssertEqual(unchanged?.mutationToken, checkpoint.mutationToken)
        XCTAssertEqual(unchanged?.record.installStatus, .pendingUser)
        XCTAssertEqual(unchanged?.record.setupProgress, .waitingForUser)
        XCTAssertEqual(unchangedCalls, 1)
        XCTAssertEqual(unchangedEvents.map(\.eventType), [.automationCreated])

        // Only the user's explicit failure report and fresh retry can recover
        // this uncertain checkpoint without claiming a prior open or install.
        await restarted.reportInstallFailed()
        guard case .setupFailed = restarted.step else { return XCTFail("Explicit failure report required") }
        await restarted.retrySetup()
        guard case .setup = restarted.step else { return XCTFail("Explicit retry required") }
        await restarted.handOffToShortcuts()
        let beforePrepare = await handoff.calls
        XCTAssertEqual(beforePrepare, 1)
        await restarted.prepareHandoff()
        guard case .userAssistedImport = restarted.step else { return XCTFail("Fresh prepare required") }
        let beforeTap = await handoff.calls
        XCTAssertEqual(beforeTap, 1)
        await restarted.handOffToShortcuts()
        guard case .waitingForUser = restarted.step else { return XCTFail("Fresh explicit tap required") }
        let finalRows = await repository.list()
        let finalCalls = await handoff.calls
        let finalEvents = await activity.list()
        XCTAssertEqual(finalRows.count, 1)
        XCTAssertEqual(finalRows.first?.id, original.id)
        XCTAssertEqual(finalRows.first?.installStatus, .pendingUser)
        XCTAssertEqual(finalRows.first?.setupProgress, .waitingForUser)
        XCTAssertEqual(finalCalls, 2)
        XCTAssertEqual(finalEvents.map(\.eventType), [.automationCreated, .setupHandoffOpened])
    }

    func testKnownFalseOpenWithWritableFailureSaveKeepsExistingFailureResult() async throws {
        let repository = HandoffFailureRepository()
        let handoff = MockShortcutsHandoff(succeeds: false)
        let machine = try make(repository: repository, handoff: handoff)
        await importReady(machine)
        let initial = await repository.list()
        let id = try XCTUnwrap(initial.first?.id)
        await machine.handOffToShortcuts()
        guard case .setupFailed(_, _, let reason) = machine.step else { return XCTFail("Known false open must fail") }
        XCTAssertEqual(reason, "Kestirmeler uygulaması açılamadı.")
        XCTAssertNil(machine.persistenceMessage)
        let failed = await repository.list()
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(failed.first?.id, id)
        XCTAssertEqual(failed.first?.installStatus, .failed)
        XCTAssertNil(failed.first?.setupProgress)
        await machine.retrySetup()
        guard case .setup = machine.step else { return XCTFail("Explicit retry must enter setup") }
        let retried = await repository.list()
        let calls = await handoff.openedURLs
        XCTAssertEqual(retried.first?.id, id)
        XCTAssertEqual(retried.first?.setupProgress, .setup)
        XCTAssertEqual(calls.count, 1)
    }

    func testPreDispatchWriteFailureDoesNotConsumeOrOpenHandoff() async throws {
        let repository = HandoffFailureRepository()
        let handoff = MockShortcutsHandoff()
        let machine = try make(repository: repository, handoff: handoff)
        await importReady(machine)
        await repository.setStorage(writable: false)
        await machine.handOffToShortcuts()
        guard case .userAssistedImport = machine.step else { return XCTFail("No dispatch means import-ready stays valid") }
        XCTAssertNotNil(machine.persistenceMessage)
        let blocked = await repository.list()
        let blockedCalls = await handoff.openedURLs
        XCTAssertEqual(blocked.first?.setupProgress, .importReady)
        XCTAssertTrue(blockedCalls.isEmpty)
        await repository.setStorage(writable: true)
        await machine.handOffToShortcuts()
        let calls = await handoff.openedURLs
        XCTAssertEqual(calls.count, 1)
        guard case .waitingForUser = machine.step else { return XCTFail("Explicit valid retry should dispatch once") }
    }

    func testFalseOpenAfterExternalPauseDeleteOrABARejectsStaleRetries() async throws {
        enum Mutation: CaseIterable, Equatable { case pause, delete, pauseThenResume }
        for mutation in Mutation.allCases {
            let repository = HandoffFailureRepository()
            let handoff = DelayedFalseThenTrueHandoff()
            let machine = try make(repository: repository, handoff: handoff)
            await importReady(machine)
            let initial = await repository.list()
            let id = try XCTUnwrap(initial.first?.id)
            let old = Task { await machine.handOffToShortcuts() }
            guard await handoff.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
            // Deliberately simulate an external mutation without UI invalidation:
            // the repository token alone must still reject the stale writes.
            switch mutation {
            case .pause:
                let changed = await repository.setActive(id, active: false)
                XCTAssertTrue(changed)
            case .delete:
                let deleted = await repository.deleteLocalRecord(id)
                XCTAssertTrue(deleted)
            case .pauseThenResume:
                let paused = await repository.setActive(id, active: false)
                let resumed = await repository.setActive(id, active: true)
                XCTAssertTrue(paused && resumed)
            }
            await handoff.gate.release()
            await old.value
            guard case .setupFailed(_, _, let reason) = machine.step else { return XCTFail("Known false open must fail") }
            XCTAssertTrue(reason.contains("kaydedilemedi"))
            XCTAssertNotNil(machine.persistenceMessage)
            await machine.retrySetup()
            await machine.handOffToShortcuts()
            await machine.confirmShortcutAdded()
            guard case .setupFailed = machine.step else { return XCTFail("Stale retry must not proceed") }
            let calls = await handoff.calls
            let records = await repository.list()
            XCTAssertEqual(calls, 1)
            switch mutation {
            case .delete:
                XCTAssertTrue(records.isEmpty)
            case .pause, .pauseThenResume:
                XCTAssertEqual(records.count, 1)
                XCTAssertEqual(records.first?.id, id)
                XCTAssertEqual(records.first?.status, mutation == .pause ? .paused : .active)
                XCTAssertEqual(records.first?.setupProgress, .waitingForUser)
                XCTAssertEqual(records.first?.installStatus, .pendingUser)
            }
        }
    }

    func testFalseOpenResultAfterCloseAndReopenCannotOverwriteNewCapture() async throws {
        let repository = HandoffFailureRepository()
        let handoff = DelayedFalseThenTrueHandoff()
        let machine = try make(repository: repository, handoff: handoff)
        await importReady(machine)
        let old = Task { await machine.handOffToShortcuts() }
        guard await handoff.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        await machine.close()
        await machine.open(prefillText: "new fixture")
        await handoff.gate.release()
        await old.value
        assertNewCapture(machine)
        XCTAssertNil(machine.persistenceMessage)
        let writes = await repository.failureSaveAttempts
        let records = await repository.list()
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(records.first?.installStatus, .pendingUser)
        XCTAssertEqual(records.first?.setupProgress, .waitingForUser)
    }

    func testCloseDuringAwaitedFailureSaveCannotOverwriteNewCapture() async throws {
        let repository = HandoffFailureRepository()
        let handoff = DelayedFalseThenTrueHandoff()
        let machine = try make(repository: repository, handoff: handoff)
        await importReady(machine)
        let old = Task { await machine.handOffToShortcuts() }
        guard await handoff.gate.waitUntilPaused() else { return XCTFail("Fixture did not pause") }
        await repository.setStorage(writable: false)
        await repository.pauseNextFailedWrite()
        await handoff.gate.release()
        guard await repository.failureGate.waitUntilPaused() else { return XCTFail("Failed write did not pause") }
        await machine.close()
        await machine.open(prefillText: "new fixture")
        await repository.failureGate.release()
        await old.value
        assertNewCapture(machine)
        XCTAssertNil(machine.persistenceMessage)
        let writes = await repository.failureSaveAttempts
        let records = await repository.list()
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(records.first?.installStatus, .pendingUser)
        XCTAssertEqual(records.first?.setupProgress, .waitingForUser)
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
