import AutomationCore
import SwiftUI

struct InstalledView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let automation: Automation
    var body: some View {
        AutomationFlowScreen(title: "Kurulum bildirimin kaydedildi.", stage: 2) {
            AutomationBadge(text: "Kurulum bildirildi")
            AutomationCard { Text(automation.name).font(.headline).accessibilityIdentifier("installedAutomationName") }
            AutomationNotice(title: "Çalışması henüz doğrulanmadı.", message: "Kestirmeler'in gerçekten çalıştığını bu uygulama henüz doğrulayamaz. Çalışma koşulunu güvenli bir şekilde test etmeni öneririz.", warning: true)
            Button("Tamam") { viewModel.showSuccess() }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("installedDoneButton")
        }
    }
}

struct SuccessView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let automation: Automation
    var body: some View {
        AutomationFlowScreen(title: "Otomasyonlarında kayıtlı.", stage: 2) {
            AutomationNotice(title: automation.name, message: "Kurulumu tamamladığını bildirdin; çalıştığı henüz doğrulanmadı.")
                .accessibilityIdentifier("successMessage")
            AutomationAsyncButton(title: "Ana ekrana dön") { await viewModel.close() }
                .buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("successCloseButton")
        }
    }
}
