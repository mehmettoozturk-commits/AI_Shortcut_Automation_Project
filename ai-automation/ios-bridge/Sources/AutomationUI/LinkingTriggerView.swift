import AutomationCore
import SwiftUI

struct LinkingTriggerView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let setup: SetupKind
    let steps: [String]
    var body: some View {
        AutomationFlowScreen(title: "Ne zaman çalışacağını bağla.", stage: 2) {
            AutomationBadge(text: "ADIM 2 / 2")
            AutomationCard { AutomationInstructionList(steps: steps) }.accessibilityIdentifier("triggerLinkingSteps")
            AutomationNotice(title: "Bu adım Kestirmeler’de tamamlanır", message: "Kestirmeyi eklemiş olman, çalışma koşulunu da bağladığın anlamına gelmez. Aşağıdaki onay yalnızca senin bildirimini kaydeder.")
            AutomationAsyncButton(title: "Çalışma koşulunu bağladım", enabled: !viewModel.isSubmitting) {
                await viewModel.confirmTriggerLinked()
            }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("confirmTriggerLinkedButton")
            AutomationAsyncButton(title: "Bağlayamadım") {
                await viewModel.reportInstallFailed(reason: "Tetikleyici bağlanamadı.")
            }.buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("reportTriggerNotLinkedButton")
        }
    }
}
