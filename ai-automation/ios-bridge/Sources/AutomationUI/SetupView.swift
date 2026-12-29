import AutomationCore
import SwiftUI

struct SetupView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let setup: SetupKind
    var body: some View {
        AutomationFlowScreen(title: "Kurulumu birlikte tamamlayalım.", stage: 2) {
            switch setup {
            case .guidedManual(let steps):
                AutomationNotice(title: "Kestirmeler’de elle kurulum", message: "Aşağıdaki adımları kendin tamamlamalısın. Tamamladığını bildirmen, çalışmanın uygulama tarafından doğrulandığı anlamına gelmez.")
                AutomationCard { AutomationInstructionList(steps: steps) }
                AutomationAsyncButton(title: "Kurulumu tamamladım", enabled: !viewModel.isSubmitting) {
                    await viewModel.confirmGuidedSetupDone()
                }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("guidedSetupDoneButton")
            case .userAssistedImport:
                AutomationBadge(text: "ADIM 1 / 2")
                AutomationNotice(title: "Önce kestirmeyi ekle", message: "Hazır şablonu Kestirmeler’de ekleyeceksin. Sonra buraya dönüp ne zaman çalışacağını bağlayacaksın.")
                AutomationAsyncButton(title: "Şablonu hazırla", enabled: !viewModel.isSubmitting) {
                    await viewModel.prepareHandoff()
                }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("prepareHandoffButton")
            }
            AutomationAsyncButton(title: "Şimdi tamamlayamıyorum") { await viewModel.close() }
                .buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("returnHomeButton")
        }
    }
}
