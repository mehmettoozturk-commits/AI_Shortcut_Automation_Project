import AutomationCore
import SwiftUI

struct UnsupportedView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let draft: DraftAutomationPlan
    let message: String
    let alternatives: [UnsupportedAlternative]
    let manualSteps: [String]?
    var body: some View {
        AutomationFlowScreen(title: "Başka bir yol deneyelim.") {
            AutomationNotice(title: "Bu istek için bir sınır var", message: message, warning: true).accessibilityIdentifier("unsupportedMessage")
            if !alternatives.isEmpty {
                Text("Bunun yerine").font(.headline)
                ForEach(alternatives) { alternative in
                    Button(alternative.description) { viewModel.chooseAlternative(alternative.id) }
                        .buttonStyle(AutomationSecondaryButtonStyle())
                }
            }
            if let manualSteps, !manualSteps.isEmpty { AutomationCard { AutomationInstructionList(steps: manualSteps) } }
            Button("İsteği değiştir") { viewModel.revise() }
                .buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("reviseButton")
        }
    }
}
