import AutomationCore
import SwiftUI

struct UserAssistedImportView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let setup: SetupKind
    var body: some View {
        AutomationFlowScreen(title: "Kestirmeyi ekle.", stage: 2) {
            AutomationBadge(text: "ADIM 1 / 2")
            Text("Sonra buraya dön, kaldığın yerden devam et.").foregroundStyle(AutomationTheme.secondary)
            AutomationCard { Label(draft.name, systemImage: "square.stack.3d.up").font(.headline) }
            AutomationInstructionList(steps: ["Kestirmeler’i aç ve hazır şablonu gözden geçir.", "Ekleme işlemini Kestirmeler’de tamamla, sonra bu uygulamaya dön."])
            AutomationAsyncButton(title: "Kestirmeler’i aç", enabled: !viewModel.isSubmitting) {
                await viewModel.handOffToShortcuts()
            }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("handOffButton")
            AutomationNotice(title: "Sonraki adım", message: "Kestirmeyi eklemek, çalışma koşulunu bağlamakla aynı şey değildir. Dönüşte iki adımı ayrı ayrı tamamlayacağız.")
        }
    }
}
