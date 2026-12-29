// Phase 4D-1 — kök View: `BuilderStep`'e göre doğru ekranı seçer.
// Phase 5A İş 0 — `.setup` ve sonrası artık gerçek ekranlara bağlı
// (bkz. SetupView/UserAssistedImportView/WaitingForUserView/
// LinkingTriggerView/InstalledView/SetupFailedView).

import AutomationCore
import SwiftUI
#if os(iOS)
import AuthenticationServices
import UIKit
#endif

public struct AutomationRootView: View {
    @StateObject private var viewModel: BuilderViewModel
    @State private var confirmingClose = false
    @State private var homePresentation = AutomationHomePresentation()
    @State private var transitionInProgress = false

    public init(viewModel: @autoclosure @escaping () -> BuilderViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel())
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let message = viewModel.persistenceMessage ?? viewModel.storageMessage {
                Text(message).font(.subheadline).foregroundStyle(AutomationTheme.warning)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(AutomationTheme.warningSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("persistenceErrorMessage")
            }
            if showsBuilderNavigation {
                HStack {
                    Text("Yeni otomasyon").font(.subheadline.weight(.semibold)).foregroundStyle(AutomationTheme.secondary)
                    Spacer()
                    Button { confirmingClose = true } label: {
                        Image(systemName: "xmark").font(.system(size: 18)).frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.plain).accessibilityLabel("Kurulum akışını kapat")
                        .accessibilityIdentifier("closeBuilderButton")
                        .disabled(transitionInProgress || viewModel.isSubmitting)
                }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(.horizontal, 24)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(transitionInProgress)
        }
        .foregroundStyle(AutomationTheme.ink)
        .background(AutomationTheme.background.ignoresSafeArea())
        .tint(AutomationTheme.accent)
        .environment(\.automationTransitionInProgress, $transitionInProgress)
        .onReceive(viewModel.$step) { homePresentation.receive($0) }
        .confirmationDialog("Akıştan çıkılsın mı?", isPresented: $confirmingClose, titleVisibility: .visible) {
            Button("Akıştan çık") {
                guard !transitionInProgress else { return }
                transitionInProgress = true
                Task {
                    defer { transitionInProgress = false }
                    await viewModel.close()
                }
            }
            Button("Devam et", role: .cancel) {}
        } message: {
            Text("Mevcut otomasyon kayıtların silinmez. Gönderilmemiş değişiklikler kaybolabilir; bekleyen kuruluma kayıtlarından devam edebilirsin.")
        }
        .task { await viewModel.restoreAccount() }
        .task(id: isIdle) { if isIdle { await viewModel.start() } }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)) { _ in
            Task { await viewModel.restoreAccount() }
        }
        #endif
    }

    private var showsBuilderNavigation: Bool {
        guard viewModel.selectedAutomation == nil else { return false }
        switch viewModel.step {
        case .idle, .capturing: return false
        default: return true
        }
    }

    /// `BuilderStep` `Equatable` değil (Codable eklemek yeterliydi, bkz.
    /// BuilderStep.swift) — `.onChange` için yalnızca "idle mi değil mi"
    /// karşılaştırılabilir basit bir izdüşüm yeterli.
    private var isIdle: Bool {
        if case .idle = viewModel.step { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        if let selected = viewModel.selectedAutomation {
            AutomationDetailView(viewModel: viewModel, automation: selected, onRevisionOpened: {
                homePresentation.beginCapture(viewModel.step)
            })
        } else {
        switch viewModel.step {
        case .idle, .capturing:
            HomeView(viewModel: viewModel, text: $homePresentation.text, section: $homePresentation.section)
        case .understanding(let draft):
            UnderstandingView(viewModel: viewModel, draft: draft)
        case .validationBlocked(let draft, let explanations):
            ValidationBlockedView(viewModel: viewModel, draft: draft, explanations: explanations)
        case .unsupported(let draft, let message, let alternatives, let manualSteps):
            UnsupportedView(viewModel: viewModel, draft: draft, message: message, alternatives: alternatives, manualSteps: manualSteps)
        case .missingInfo(let draft, let question):
            MissingInfoView(viewModel: viewModel, draft: draft, question: question)
        case .previewConfirm(let draft, let missingPermissions, let disclosures):
            ReadyView(viewModel: viewModel, draft: draft, missingPermissions: missingPermissions, disclosures: disclosures)
        case .setup(let draft, let setup):
            SetupView(viewModel: viewModel, draft: draft, setup: setup)
        case .userAssistedImport(let draft, let setup):
            UserAssistedImportView(viewModel: viewModel, draft: draft, setup: setup)
        case .waitingForUser(let draft, let setup):
            WaitingForUserView(viewModel: viewModel, draft: draft, setup: setup)
        case .linkingTrigger(let draft, let setup, let steps):
            LinkingTriggerView(viewModel: viewModel, draft: draft, setup: setup, steps: steps)
        case .installed(let automation):
            InstalledView(viewModel: viewModel, automation: automation)
        case .success(let automation):
            SuccessView(viewModel: viewModel, automation: automation)
        case .setupFailed(let draft, let setup, let reason):
            SetupFailedView(viewModel: viewModel, draft: draft, setup: setup, reason: reason)
        }
        }
    }
}
