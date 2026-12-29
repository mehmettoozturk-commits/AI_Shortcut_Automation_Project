import AutomationCore
import SwiftUI

struct MissingInfoView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let question: MissingInfoField
    @State private var freeText = ""
    var body: some View {
        AutomationFlowScreen(title: "Bir ayrıntıyı tamamlayalım.") {
            Text(question.question).font(.title2.weight(.semibold)).accessibilityIdentifier("missingInfoQuestion")
            if question.options.isEmpty {
                AutomationCard {
                    TextField("Cevabın", text: $freeText).textFieldStyle(.plain).accessibilityIdentifier("missingInfoFreeText")
                        .onChange(of: freeText) { _ in
                            if question.id == "battery_level" { viewModel.clearBatteryAnswerValidation() }
                        }
                }
                AutomationAsyncButton(title: "Devam et", enabled: !freeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    await viewModel.answerMissingInfo(freeText)
                }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("missingInfoFreeTextSubmit")
            } else {
                ForEach(question.options, id: \.self) { option in
                    AutomationAsyncButton(title: option) { await viewModel.answerMissingInfo(option) }
                        .buttonStyle(AutomationSecondaryButtonStyle())
                }
            }
            if question.id == "battery_level", let message = viewModel.batteryAnswerValidationMessage {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AutomationTheme.warning)
                    .accessibilityIdentifier("batteryAnswerValidationMessage")
            }
            if question.optional {
                AutomationAsyncButton(title: "Şimdilik geç") { await viewModel.skipMissingInfo() }
                    .buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("missingInfoSkip")
            }
        }
    }
}
