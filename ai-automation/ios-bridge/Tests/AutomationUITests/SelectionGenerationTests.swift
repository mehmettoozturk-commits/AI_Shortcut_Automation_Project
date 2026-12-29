import XCTest
@testable import AutomationCore
@testable import AutomationUI

private actor DelayedDetailRepository: AutomationRepository {
    let base: InMemoryAutomationRepository
    private var pending: CheckedContinuation<Bool, Never>?
    private var entered = false
    private var delayList = false
    init(_ records: [Automation]) { base = InMemoryAutomationRepository(seed: records) }
    func list() async -> [Automation] {
        if delayList {
            delayList = false
            _ = await gate()
        }
        return await base.list()
    }
    func delayNextList() { delayList = true }
    func storageState() async -> AutomationStorageState { .ready }
    func snapshot(_ id: String) async -> AutomationRecordSnapshot? { await base.snapshot(id) }
    func save(_ automation: Automation) async -> Bool { await base.save(automation) }
    func compareAndSave(_ automation: Automation, expected: UUID?) async -> UUID? {
        await base.compareAndSave(automation, expected: expected)
    }
    private func gate() async -> Bool {
        await withCheckedContinuation { pending = $0; entered = true }
    }
    func hasEntered() -> Bool { entered }
    func release(_ accepted: Bool) { pending?.resume(returning: accepted); pending = nil }
    func setActive(_ id: String, active: Bool) async -> Bool {
        guard await gate() else { return false }
        return await base.setActive(id, active: active)
    }
    func deleteLocalRecord(_ id: String) async -> Bool {
        guard await gate() else { return false }
        return await base.deleteLocalRecord(id)
    }
}

@MainActor final class SelectionGenerationTests: XCTestCase {
    private func record(_ id: String) -> Automation {
        Automation(id: id, userId: "local", name: id, platform: .ios, status: .active,
            trigger: TriggerDTO(type: "ios.battery.level_below", device: nil),
            workflow: [.action(type: "ios.notification.show", params: nil)], version: 1,
            createdAt: Date(), updatedAt: Date(), requiresGuidedSetup: false, installStatus: .installed)
    }
    private func fixture() throws -> (BuilderViewModel, DelayedDetailRepository, Automation, Automation) {
        let a = record("A"), b = record("B")
        let repo = DelayedDetailRepository([a,b])
        let registry = try CapabilityRegistry.loadFromBundle()
        let machine = BuilderMachine(registry: registry, planner: MockPlanner(registry: registry),
            permissions: MockPermissionService(granted: []), setup: MockSetupService(),
            shortcutsHandoff: MockShortcutsHandoff(), repository: repo, device: DeviceContext(osVersion: 26, hasCarPlay: false))
        return (BuilderViewModel(machine: machine, registry: registry, repository: repo), repo, a, b)
    }
    private func wait(_ repo: DelayedDetailRepository) async -> Bool {
        for _ in 0..<500 {
            if await repo.hasEntered() { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("fixture gate not entered")
        return false
    }
    func testPauseAAfterSelectingBCannotReselectA() async throws {
        let (vm, repo, a, b) = try fixture()
        vm.showAutomation(a)
        let work = Task { await vm.toggleLocalPause() }
        guard await wait(repo) else { return }
        vm.showAutomation(b)
        await repo.release(true); await work.value
        XCTAssertEqual(vm.selectedAutomation?.id, b.id)
        XCTAssertEqual(vm.automations.first(where: {$0.id == a.id})?.status, .paused)
    }
    func testDeleteADoesNotDismissB() async throws {
        let (vm, repo, a, b) = try fixture()
        vm.showAutomation(a)
        let work = Task { await vm.deleteSelectedLocalRecord() }
        guard await wait(repo) else { return }
        vm.showAutomation(b)
        await repo.release(true); await work.value
        XCTAssertEqual(vm.selectedAutomation?.id, b.id)
        XCTAssertFalse(vm.automations.contains(where: {$0.id == a.id}))
    }
    func testSameIDABADoesNotPublishObsoleteResult() async throws {
        let (vm, repo, a, b) = try fixture()
        vm.showAutomation(a)
        let work = Task { await vm.toggleLocalPause() }
        guard await wait(repo) else { return }
        vm.showAutomation(b); vm.showAutomation(a)
        await repo.release(true); await work.value
        XCTAssertEqual(vm.selectedAutomation?.status, .active)
        XCTAssertEqual(vm.automations.first(where: {$0.id == a.id})?.status, .paused)
    }
    func testDismissReenterSameIDDoesNotPublishObsoleteFailure() async throws {
        let (vm, repo, a, _) = try fixture()
        vm.showAutomation(a)
        let work = Task { await vm.deleteSelectedLocalRecord() }
        guard await wait(repo) else { return }
        vm.dismissAutomation(); vm.showAutomation(a)
        await repo.release(false); await work.value
        XCTAssertNil(vm.lifecycleMessage)
        XCTAssertEqual(vm.selectedAutomation?.id, a.id)
    }
    func testRevisionSuspendedBeforeReadCannotStartBuilderAfterNewSelection() async throws {
        let (vm, repo, a, b) = try fixture()
        vm.showAutomation(a)
        await repo.delayNextList()
        let work = Task { await vm.editSelectedAsNewSetup() }
        guard await wait(repo) else { return }
        vm.showAutomation(b)
        await repo.release(true); await work.value
        XCTAssertEqual(vm.selectedAutomation?.id, b.id)
        XCTAssertNil(vm.lifecycleMessage)
        guard case .idle = vm.step else { return XCTFail("obsolete revision opened builder") }
    }
    func testCurrentOperationStillPublishes() async throws {
        let (vm, repo, a, _) = try fixture()
        vm.showAutomation(a)
        let work = Task { await vm.toggleLocalPause() }
        guard await wait(repo) else { return }
        await repo.release(true); await work.value
        XCTAssertEqual(vm.selectedAutomation?.status, .paused)
    }
}
