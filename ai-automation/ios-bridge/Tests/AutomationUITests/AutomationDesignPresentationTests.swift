import XCTest
import Combine
import SwiftUI
import AutomationCore
@testable import AutomationUI

final class AutomationDesignPresentationTests: XCTestCase {
    func testNavigationKeepsAllThreeDestinationsDistinct() {
        XCTAssertEqual(AutomationHomeSection.allCases.map(\.rawValue), ["start", "automations", "templates"])
        XCTAssertEqual(Set(AutomationHomeSection.allCases.map(\.title)).count, 3)
        XCTAssertTrue(AutomationHomeSection.allCases.allSatisfy { !$0.symbol.isEmpty })
    }
    func testHomeTabLayoutUsesNativeMenuOnlyAtAccessibilitySizes() {
        let normal: [DynamicTypeSize] = [.xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge]
        let accessible: [DynamicTypeSize] = [.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5]
        XCTAssertEqual(Set(normal + accessible), Set(DynamicTypeSize.allCases))
        for size in normal {
            XCTAssertFalse(AutomationHomeTabLayout.usesNativeMenu(size), "Normal design must remain unchanged")
        }
        for size in accessible {
            XCTAssertTrue(AutomationHomeTabLayout.usesNativeMenu(size), "Accessible type must not be capped")
        }
    }

    @MainActor
    func testAccessibleMenuDisabledDuringPendingOrActiveVoice() throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .active)
        var published = 0
        let observation = gate.objectWillChange.sink { published += 1 }
        defer { observation.cancel() }
        func disabled(_ submitting: Bool = false, _ recording: Bool = false) -> Bool {
            AutomationHomeTabLayout.menuIsDisabled(isSubmitting: submitting, voicePending: gate.hasPendingIntent, voiceRecording: recording)
        }
        XCTAssertFalse(disabled())
        XCTAssertTrue(disabled(true))
        XCTAssertTrue(disabled(false, true))
        let first = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertTrue(disabled())
        XCTAssertGreaterThan(published, 0, "Pending must notify the actual observed gate")
        gate.retire()
        XCTAssertFalse(disabled())
        let second = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        let count = published
        gate.complete(first)
        XCTAssertTrue(disabled())
        XCTAssertEqual(published, count, "Old completion cannot clear newer pending state")
        gate.complete(second)
        XCTAssertFalse(disabled())
        XCTAssertGreaterThan(published, count)
        XCTAssertTrue(disabled(false, true), "Active recording remains blocked after pending completes")
        let third = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        gate.disappear()
        XCTAssertFalse(disabled())
        XCTAssertFalse(gate.accepts(third, section: .start, accountOpen: false))
    }

    func testInstallationStatusNeverClaimsExecution() {
        XCTAssertEqual(AutomationStatusPresentation.installation(.installed), "Kurulum bildirildi")
        XCTAssertEqual(AutomationStatusPresentation.installation(.pendingUser), "Kurulum bekliyor")
        XCTAssertEqual(AutomationStatusPresentation.installation(.failed), "Başarısız bildirildi")
        for status in [InstallStatus.installed, .pendingUser, .failed] {
            XCTAssertFalse(AutomationStatusPresentation.installation(status).lowercased().contains("çalışıyor"))
        }
    }
    func testLocalStatusAlwaysIdentifiesAppScope() {
        for status in [AutomationStatus.active, .paused, .draft, .archived] {
            XCTAssertTrue(AutomationStatusPresentation.local(status).hasPrefix("Uygulama"))
        }
        XCTAssertEqual(AutomationStatusPresentation.local(.paused), "Uygulamada duraklatıldı")
    }
}

extension AutomationDesignPresentationTests {
    private var draft: DraftAutomationPlan {
        DraftAutomationPlan(name: "Örnek", trigger: TriggerDTO(type: "ios.battery.falls_below"), steps: [])
    }
    func testRevisionTextSurvivesRepeatedCaptureUpdatesAndDetailNavigation() {
        var state = AutomationHomePresentation()
        state.receive(.capturing(text: "", draft: draft, notUnderstood: false))
        state.text = "Yüzde 30 olsun"
        state.section = .automations
        // Detail selection does not change BuilderStep; even a duplicate publication cannot erase edits.
        state.receive(.capturing(text: "", draft: draft, notUnderstood: false))
        XCTAssertEqual(state.text, "Yüzde 30 olsun")
        XCTAssertEqual(state.section, .automations)
    }
    func testNewRevisionResetsInputExactlyOnceAndReturnsToStart() {
        var state = AutomationHomePresentation()
        state.receive(.capturing(text: "İlk istek", draft: nil, notUnderstood: false))
        state.receive(.understanding(draft: draft))
        state.section = .automations
        state.receive(.capturing(text: "", draft: draft, notUnderstood: false))
        XCTAssertEqual(state.text, "")
        XCTAssertEqual(state.section, .start)
        state.text = "Değişiklik"
        state.receive(.capturing(text: "", draft: draft, notUnderstood: false))
        XCTAssertEqual(state.text, "Değişiklik")
    }
    func testExplicitCloseClearsPresentationWithoutMutatingAutomationData() {
        var state = AutomationHomePresentation()
        state.receive(.capturing(text: "İstek", draft: draft, notUnderstood: false))
        state.section = .templates
        state.receive(.idle)
        XCTAssertEqual(state.text, "")
        XCTAssertEqual(state.section, .start)
    }
}

extension AutomationDesignPresentationTests {
    func testExplicitNewRevisionReplacesUnrelatedCapturePresentation() {
        var state = AutomationHomePresentation()
        state.receive(.capturing(text: "Başka bir istek", draft: nil, notUnderstood: false))
        state.section = .automations
        state.beginCapture(.capturing(text: "", draft: draft, notUnderstood: false))
        XCTAssertEqual(state.text, "")
        XCTAssertEqual(state.section, .start)
        state.text = "Yeni düzeltme"
        state.receive(.capturing(text: "", draft: draft, notUnderstood: false))
        XCTAssertEqual(state.text, "Yeni düzeltme")
    }
}

extension AutomationDesignPresentationTests {
    @MainActor
    func testVoiceIntentQueuedStartAndTabABA() throws {
        let gate = AutomationVoiceIntentGate()
        XCTAssertNil(gate.begin(section: .start, accountOpen: false))
        gate.appear(scenePhase: .active)
        let old = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertNil(gate.begin(section: .start, accountOpen: false))
        gate.retire() // synchronous tab action, before queued Task
        XCTAssertFalse(gate.accepts(old, section: .automations, accountOpen: false))
        gate.retire() // return to Start
        XCTAssertFalse(gate.accepts(old, section: .start, accountOpen: false))
        let fresh = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        gate.complete(old)
        XCTAssertTrue(gate.accepts(fresh, section: .start, accountOpen: false))
    }

    @MainActor
    func testVoiceIntentAccountAndDisappearFencePermissionCompletion() throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .active)
        let old = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertFalse(gate.accepts(old, section: .start, accountOpen: true))
        gate.retire() // synchronous account open
        XCTAssertNil(gate.begin(section: .start, accountOpen: true))
        XCTAssertFalse(gate.accepts(old, section: .start, accountOpen: false)) // sheet closed
        let fresh = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        gate.disappear()
        XCTAssertFalse(gate.accepts(fresh, section: .start, accountOpen: false))
        gate.appear(scenePhase: .active)
        XCTAssertFalse(gate.accepts(fresh, section: .start, accountOpen: false))
    }

    @MainActor
    func testVoiceIntentSendRetiresAndValidCompletionAllowsAnotherTap() throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .active)
        XCTAssertNil(gate.begin(section: .templates, accountOpen: false))
        let valid = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertTrue(gate.accepts(valid, section: .start, accountOpen: false))
        gate.complete(valid)
        XCTAssertFalse(gate.accepts(valid, section: .start, accountOpen: false))
        let next = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        gate.retire() // synchronous submit
        XCTAssertFalse(gate.accepts(next, section: .start, accountOpen: false))
    }
}

extension AutomationDesignPresentationTests {
    @MainActor
    func testActuallyQueuedVoiceTaskCannotStartAfterSynchronousAccountOpen() async throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .active)
        let ticket = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        let deferred = Task { @MainActor in
            defer { gate.complete(ticket) }
            return gate.accepts(ticket, section: .start, accountOpen: false)
        }
        // No suspension until the owner opens/closes the account sheet.
        gate.retire()
        let staleAllowed = await deferred.value
        XCTAssertFalse(staleAllowed)
        let next = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        let clean = Task { @MainActor in
            defer { gate.complete(next) }
            return gate.accepts(next, section: .start, accountOpen: false)
        }
        let currentAllowed = await clean.value
        XCTAssertTrue(currentAllowed)
    }
}


extension AutomationDesignPresentationTests {
    @MainActor
    func testQueuedVoiceCannotStartAcrossInactiveOrBackgroundABA() async throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .inactive)
        XCTAssertNil(gate.begin(section: .start, accountOpen: false))
        gate.sceneChanged(.active)
        let old = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        let delayed = Task { @MainActor in
            gate.beginPermission(old, section: .start, accountOpen: false)
        }
        gate.sceneChanged(.inactive) // queued tap never reached its permission stage
        gate.sceneChanged(.background)
        gate.sceneChanged(.active)
        let delayedAllowed = await delayed.value
        XCTAssertFalse(delayedAllowed)
        XCTAssertFalse(gate.accepts(old, section: .start, accountOpen: false))
        let fresh = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertTrue(gate.beginPermission(fresh, section: .start, accountOpen: false))
        XCTAssertTrue(gate.canStartCapture(fresh, section: .start, accountOpen: false))
        gate.complete(old)
        XCTAssertTrue(gate.canStartCapture(fresh, section: .start, accountOpen: false))
    }

    @MainActor
    func testInactivePermissionModalPreservesIntentButNeverAdmitsCapture() throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .active)
        let ticket = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertFalse(gate.canStartCapture(ticket, section: .start, accountOpen: false))
        XCTAssertTrue(gate.beginPermission(ticket, section: .start, accountOpen: false))
        XCTAssertFalse(gate.beginPermission(ticket, section: .start, accountOpen: false))
        gate.sceneChanged(.inactive)
        XCTAssertTrue(gate.accepts(ticket, section: .start, accountOpen: false))
        XCTAssertFalse(gate.canStartCapture(ticket, section: .start, accountOpen: false))
        XCTAssertNil(gate.begin(section: .start, accountOpen: false))
        gate.sceneChanged(.active)
        XCTAssertTrue(gate.canStartCapture(ticket, section: .start, accountOpen: false))
        gate.sceneChanged(.inactive)
        // Native permission completed while inactive: no capture and no queued revival.
        gate.complete(ticket)
        gate.sceneChanged(.active)
        XCTAssertFalse(gate.canStartCapture(ticket, section: .start, accountOpen: false))
    }

    @MainActor
    func testBackgroundRetiresInFlightPermissionEvenAfterForegroundReturn() throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .active)
        let old = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertTrue(gate.beginPermission(old, section: .start, accountOpen: false))
        gate.sceneChanged(.inactive)
        gate.sceneChanged(.background)
        XCTAssertFalse(gate.accepts(old, section: .start, accountOpen: false))
        XCTAssertNil(gate.begin(section: .start, accountOpen: false))
        gate.sceneChanged(.active)
        XCTAssertFalse(gate.canStartCapture(old, section: .start, accountOpen: false))
        let new = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertTrue(gate.beginPermission(new, section: .start, accountOpen: false))
        gate.complete(old)
        XCTAssertTrue(gate.canStartCapture(new, section: .start, accountOpen: false))
    }
}


extension AutomationDesignPresentationTests {
    @MainActor
    func testSceneRetirementRequiresStopForLiveRecordingAndBackground() throws {
        let gate = AutomationVoiceIntentGate()
        gate.appear(scenePhase: .active)
        let ticket = try XCTUnwrap(gate.begin(section: .start, accountOpen: false))
        XCTAssertTrue(gate.beginPermission(ticket, section: .start, accountOpen: false))
        XCTAssertFalse(gate.sceneChanged(.inactive, recording: false)) // modal only
        XCTAssertTrue(gate.accepts(ticket, section: .start, accountOpen: false))
        XCTAssertTrue(gate.sceneChanged(.inactive, recording: true)) // live capture must stop
        XCTAssertFalse(gate.accepts(ticket, section: .start, accountOpen: false))
        XCTAssertTrue(gate.sceneChanged(.background, recording: false)) // pending stop/drain also
        XCTAssertFalse(gate.sceneChanged(.active, recording: false)) // never restart automatically
    }
}
