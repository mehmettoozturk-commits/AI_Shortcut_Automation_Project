import AutomationCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Presentation only. These tokens never change setup, permission or storage state.
enum AutomationTheme {
    static let background = adaptive(0xF5F7F7, 0x111C20)
    static let surface = adaptive(0xFFFFFF, 0x1B2A30)
    static let ink = adaptive(0x152D35, 0xEDF4F3)
    static let secondary = adaptive(0x5A6C73, 0xB2C2C6)
    static let accent = adaptive(0x096B60, 0x83D8C8)
    static let onAccent = adaptive(0xFFFFFF, 0x082D27)
    static let accentSoft = adaptive(0xE3F1EC, 0x153E36)
    static let border = adaptive(0xDCE4E5, 0x3C5158)
    static let warning = adaptive(0x855B13, 0xFFD58B)
    static let warningSoft = adaptive(0xFFF2D8, 0x3B2D17)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255)
        }
        #if canImport(UIKit)
        return Color(UIColor { traits in
            let (r, g, b) = components(traits.userInterfaceStyle == .dark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        })
        #elseif canImport(AppKit)
        return Color(NSColor(name: nil) { appearance in
            let (r, g, b) = components(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
            return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
        })
        #else
        let (r, g, b) = components(light)
        return Color(red: Double(r), green: Double(g), blue: Double(b))
        #endif
    }
}

enum AutomationHomeSection: String, CaseIterable, Identifiable {
    case start, automations, templates
    var id: String { rawValue }
    var title: String {
        switch self { case .start: "Başla"; case .automations: "Otomasyonlar"; case .templates: "Şablonlar" }
    }
    var symbol: String {
        switch self { case .start: "sparkle"; case .automations: "square.stack.3d.up"; case .templates: "square.grid.2x2" }
    }
}

/// Keep the restored compact design at regular sizes; allow full accessible
/// text scaling in a single native destination menu at accessibility sizes only.
enum AutomationHomeTabLayout {
    static func usesNativeMenu(_ size: DynamicTypeSize) -> Bool {
        size.isAccessibilitySize
    }

    static func menuIsDisabled(isSubmitting: Bool, voicePending: Bool, voiceRecording: Bool) -> Bool {
        isSubmitting || voicePending || voiceRecording
    }
}

/// Synchronous UI intent fence for deferred dictation startup. A new appearance
/// or returning to the same tab/sheet cannot revive an earlier tap.
@MainActor
final class AutomationVoiceIntentGate: ObservableObject {
    private var visible = false
    private var phase: ScenePhase = .background
    private var permissionStarted = false
    @Published private var pending: UUID?
    var hasPendingIntent: Bool { pending != nil }

    func appear(scenePhase: ScenePhase) {
        visible = true
        _ = sceneChanged(scenePhase)
    }
    func disappear() { visible = false; retire() }
    func retire() { permissionStarted = false; pending = nil }

    // A transient inactive permission sheet may preserve only an already
    // entered permission wait. A queued tap or live recording has no such
    // exception. Actual background always retires before any later callback.
    @discardableResult
    func sceneChanged(_ next: ScenePhase, recording: Bool = false) -> Bool {
        phase = next
        switch next {
        case .active:
            return false
        case .inactive:
            if recording || !permissionStarted { retire() }
            return recording
        case .background:
            retire()
            return true
        @unknown default:
            phase = .background
            retire()
            return true
        }
    }

    func begin(section: AutomationHomeSection, accountOpen: Bool) -> UUID? {
        guard visible, phase == .active, section == .start, !accountOpen, pending == nil else { return nil }
        let ticket = UUID()
        permissionStarted = false
        pending = ticket
        return ticket
    }

    func accepts(_ ticket: UUID, section: AutomationHomeSection, accountOpen: Bool) -> Bool {
        visible && (phase == .active || (phase == .inactive && permissionStarted))
            && section == .start && !accountOpen && pending == ticket
    }

    func beginPermission(_ ticket: UUID, section: AutomationHomeSection, accountOpen: Bool) -> Bool {
        guard phase == .active, !permissionStarted,
              accepts(ticket, section: section, accountOpen: accountOpen) else { return false }
        permissionStarted = true
        return true
    }

    func canStartCapture(_ ticket: UUID, section: AutomationHomeSection, accountOpen: Bool) -> Bool {
        phase == .active && permissionStarted && accepts(ticket, section: section, accountOpen: accountOpen)
    }

    func complete(_ ticket: UUID) {
        if pending == ticket { retire() }
    }
}

/// Home presentation survives detail navigation. A new capture session resets once, not on appearance.
struct AutomationHomePresentation {
    var text = ""
    var section: AutomationHomeSection = .start
    private var wasCapturing = false
    mutating func beginCapture(_ step: BuilderStep) {
        guard case .capturing(let captured, _, _) = step else { return }
        text = captured
        section = .start
        wasCapturing = true
    }
    mutating func receive(_ step: BuilderStep) {
        if case .capturing(let captured, _, _) = step {
            if !wasCapturing { text = captured; section = .start }
            wasCapturing = true
        } else {
            wasCapturing = false
            if case .idle = step { text = ""; section = .start }
        }
    }
}

enum AutomationStatusPresentation {
    static func installation(_ status: InstallStatus) -> String {
        switch status {
        case .installed: "Kurulum bildirildi"
        case .pendingUser: "Kurulum bekliyor"
        case .failed: "Başarısız bildirildi"
        }
    }
    static func local(_ status: AutomationStatus) -> String {
        switch status {
        case .active: "Uygulama kaydı etkin"
        case .paused: "Uygulamada duraklatıldı"
        case .draft: "Uygulama taslağı"
        case .archived: "Uygulamada arşivlendi"
        }
    }
}

struct AutomationPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 24)
            .padding(.horizontal, 18).padding(.vertical, 14)
            .foregroundStyle(AutomationTheme.onAccent)
            .background(AutomationTheme.accent.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45), in: RoundedRectangle(cornerRadius: 17))
            .contentShape(RoundedRectangle(cornerRadius: 17))
    }
}

struct AutomationSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 24)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .foregroundStyle(AutomationTheme.accent)
            .background(AutomationTheme.surface.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(AutomationTheme.border, lineWidth: 1))
    }
}

struct AutomationCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content.frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(AutomationTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(AutomationTheme.border, lineWidth: 1))
    }
}

struct AutomationBadge: View {
    let text: String
    var warning = false
    var body: some View {
        Text(text).font(.caption.weight(.semibold))
            .foregroundStyle(warning ? AutomationTheme.warning : AutomationTheme.accent)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(warning ? AutomationTheme.warningSoft : AutomationTheme.accentSoft, in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct AutomationNotice: View {
    let title: String
    let message: String
    var warning = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "info.circle").font(.subheadline.weight(.semibold))
            if !message.isEmpty { Text(message).font(.subheadline) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        .foregroundStyle(warning ? AutomationTheme.warning : AutomationTheme.accent)
        .background(warning ? AutomationTheme.warningSoft : AutomationTheme.accentSoft, in: RoundedRectangle(cornerRadius: 20))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct AutomationProgress: View {
    let current: Int
    private let labels = ["Anlat", "Plan", "Kurulum"]
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(labels.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(index <= current ? AutomationTheme.accent : AutomationTheme.border).frame(height: 3)
                    Text(labels[index]).font(.caption.weight(index == current ? .semibold : .regular))
                        .foregroundStyle(index <= current ? AutomationTheme.accent : AutomationTheme.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("Aşama \(current + 1) / 3: \(labels[min(max(current, 0), 2)])")
    }
}

/// One scroll container owns each screen; content grows with Dynamic Type and the keyboard.
struct AutomationFlowScreen<Content: View>: View {
    let title: String
    var stage: Int = 1
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                AutomationProgress(current: stage)
                Text(title).font(.largeTitle.weight(.bold)).foregroundStyle(AutomationTheme.ink)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                content
            }.frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 24).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .top)
        }.background(AutomationTheme.background)
    }
}

struct AutomationPlanCards: View {
    let trigger: String
    let actions: [String]
    var triggerIdentifier = "triggerSummary"
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            planCard(title: "NE ZAMAN?", symbol: "clock", text: trigger, identifier: triggerIdentifier)
            Image(systemName: "arrow.down").foregroundStyle(AutomationTheme.accent).padding(.leading, 30).accessibilityHidden(true)
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                planCard(title: actions.count > 1 ? "ADIM \(index + 1)" : "NE OLSUN?", symbol: "bolt", text: action, identifier: "actionSummary")
            }
        }
    }
    private func planCard(title: String, symbol: String, text: String, identifier: String) -> some View {
        AutomationCard {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: symbol).font(.title3).foregroundStyle(AutomationTheme.accent)
                    .frame(width: 44, height: 44).background(AutomationTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(AutomationTheme.secondary)
                    Text(text).font(.headline).foregroundStyle(AutomationTheme.ink).accessibilityIdentifier(identifier)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct AutomationInstructionList: View {
    let steps: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 14) {
                    Text("\(index + 1)").font(.caption.weight(.semibold))
                        .frame(width: 28, height: 28).background(AutomationTheme.accentSoft, in: Circle()).foregroundStyle(AutomationTheme.accent)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct AutomationTransitionKey: EnvironmentKey {
    static let defaultValue: Binding<Bool> = .constant(false)
}
extension EnvironmentValues {
    var automationTransitionInProgress: Binding<Bool> {
        get { self[AutomationTransitionKey.self] }
        set { self[AutomationTransitionKey.self] = newValue }
    }
}

/// Suppress repeated and competing actions, including navigation, during a transition.
struct AutomationAsyncButton: View {
    let title: String
    var enabled = true
    let action: () async -> Void
    @State private var busy = false
    @Environment(\.automationTransitionInProgress) private var sharedBusy
    var body: some View {
        Button {
            guard !busy, !sharedBusy.wrappedValue else { return }
            busy = true
            sharedBusy.wrappedValue = true
            Task {
                defer { busy = false; sharedBusy.wrappedValue = false }
                await action()
            }
        } label: {
            HStack(spacing: 10) {
                if busy { ProgressView().accessibilityLabel("İşlem sürüyor") }
                Text(title)
            }
        }.disabled(busy || !enabled)
    }
}
