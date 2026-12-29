import AutomationCore
import SwiftUI

struct ValidationBlockedView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let explanations: [String]
    var body: some View {
        AutomationFlowScreen(title: "Planı henüz kuramıyoruz.") {
            Text("İsteğini anladım, ama henüz kuramıyorum.").font(.headline).accessibilityIdentifier("validationBlockedTitle")
            AutomationPlanCards(trigger: viewModel.triggerSummary(for: draft), actions: viewModel.actionSummaries(for: draft))
            ForEach(Array(explanations.enumerated()), id: \.offset) { _, explanation in
                AutomationNotice(title: "Kontrol gereken bir adım var", message: explanation, warning: true)
            }
            Button("İsteği değiştir") { viewModel.revise() }
                .buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("reviseBlockedPlanButton")
            AutomationAsyncButton(title: "Kapat") { await viewModel.close() }
                .buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("closeBlockedPlanButton")
        }
    }
}
