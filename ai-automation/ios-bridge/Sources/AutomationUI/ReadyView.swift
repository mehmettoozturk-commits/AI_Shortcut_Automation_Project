import AutomationCore
import SwiftUI

struct ReadyView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let missingPermissions: [String]
    let disclosures: [String]
    var triggerPreview: String { viewModel.triggerSummary(for: draft) }
    var body: some View {
        AutomationFlowScreen(title: "Planını kontrol et.") {
            AutomationPlanCards(trigger: triggerPreview, actions: viewModel.actionSummaries(for: draft), triggerIdentifier: "readyTriggerPreview")
            if !missingPermissions.isEmpty {
                AutomationNotice(title: "Gereken izinler", message: missingPermissions.joined(separator: ", "), warning: true)
                    .accessibilityIdentifier("missingPermissionsNote")
            }
            AutomationNotice(title: "Kurulumda birlikte ilerleyeceğiz.", message: "Gereken son adımları göstereceğiz. Planın hazır olması, otomasyonun kurulduğu veya çalıştığı anlamına gelmez.")
            ForEach(Array(disclosures.enumerated()), id: \.offset) { _, disclosure in
                Label(disclosure, systemImage: "info.circle").font(.subheadline).foregroundStyle(AutomationTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AutomationAsyncButton(title: "Kuruluma geç", enabled: !viewModel.isSubmitting) {
                await viewModel.createAutomation()
            }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("createAutomationButton")
            Button("İsteği değiştir") { viewModel.edit() }
                .buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("reviseButton")
        }
    }
}
