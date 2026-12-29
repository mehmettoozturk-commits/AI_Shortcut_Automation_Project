import AutomationCore
import SwiftUI

struct SetupFailedView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let setup: SetupKind
    let reason: String
    var body: some View {
        AutomationFlowScreen(title: "Kurulum tamamlanamadı.", stage: 2) {
            AutomationNotice(title: "Bir adım eksik kaldı", message: reason, warning: true).accessibilityIdentifier("setupFailedReason")
            AutomationAsyncButton(title: "Tekrar dene", enabled: !viewModel.isSubmitting) { await viewModel.retrySetup() }
                .buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("retrySetupButton")
            AutomationAsyncButton(title: "Ana ekrana dön") { await viewModel.close() }
                .buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("setupFailedCloseButton")
        }
    }
}
