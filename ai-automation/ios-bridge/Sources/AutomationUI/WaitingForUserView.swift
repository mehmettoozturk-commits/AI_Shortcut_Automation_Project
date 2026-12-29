import AutomationCore
import SwiftUI

struct WaitingForUserView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let setup: SetupKind
    var body: some View {
        AutomationFlowScreen(title: "Kestirmeyi ekledin mi?", stage: 2) {
            AutomationBadge(text: "ADIM 1 / 2")
            AutomationCard { Label(draft.name, systemImage: "square.stack.3d.up").font(.headline) }
            AutomationNotice(title: "Sonucu sen doğrula", message: "Kestirmeler’de ne yaptığını buradan göremiyoruz. Yalnızca şablonu gerçekten eklediysen devam et.")
            AutomationAsyncButton(title: "Kestirmeyi ekledim", enabled: !viewModel.isSubmitting) {
                await viewModel.confirmShortcutAdded()
            }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("confirmShortcutAddedButton")
            AutomationAsyncButton(title: "Ekleyemedim", enabled: !viewModel.isSubmitting) {
                await viewModel.reportInstallFailed(reason: "Kestirme Shortcuts'a eklenemedi.")
            }.buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("reportShortcutNotAddedButton")
        }
    }
}
