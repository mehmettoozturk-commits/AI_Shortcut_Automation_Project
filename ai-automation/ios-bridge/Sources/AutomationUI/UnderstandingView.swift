import AutomationCore
import SwiftUI

struct UnderstandingView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    var body: some View {
        AutomationFlowScreen(title: "Seni böyle anladım.") {
            AutomationPlanCards(trigger: viewModel.triggerSummary(for: draft), actions: viewModel.actionSummaries(for: draft))
            AutomationAsyncButton(title: "Doğru, devam et", enabled: !viewModel.isSubmitting) {
                await viewModel.confirmUnderstanding()
            }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("confirmButton")
            Button("İsteği değiştir") { viewModel.revise() }
                .buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("reviseButton")
        }
    }
}
