import AutomationCore
import SwiftUI

/// A local record is not evidence that the corresponding Shortcuts artifact
/// exists or is enabled. Keep those states visibly separate.
struct AutomationDetailView: View {
    @ObservedObject var viewModel: BuilderViewModel
    let automation: Automation
    var onRevisionOpened: () -> Void = {}
    @State private var confirmLocalDelete = false
    @Environment(\.automationTransitionInProgress) private var sharedBusy

    private var draft: DraftAutomationPlan {
        DraftAutomationPlan(name: automation.name, trigger: automation.trigger, steps: automation.workflow)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button { viewModel.dismissAutomation() } label: {
                    Label("Otomasyonlar", systemImage: "chevron.left").frame(minHeight: 44)
                }.buttonStyle(.plain).foregroundStyle(AutomationTheme.accent).accessibilityIdentifier("detailBackButton")

                Text(automation.name).font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
                AutomationBadge(text: statusText, warning: automation.installStatus != .installed).accessibilityIdentifier("detailStatus")
                Text(localStatusText).font(.caption).foregroundStyle(AutomationTheme.secondary).accessibilityIdentifier("detailLocalLifecycle")
                AutomationPlanCards(trigger: viewModel.triggerSummary(for: draft), actions: viewModel.actionSummaries(for: draft))
                AutomationNotice(title: "Çalışması henüz doğrulanmadı.", message: "Bu kayıt uygulamada saklanır. Kestirmeler'deki otomasyonun gerçekten çalıştığını buradan doğrulayamıyoruz.", warning: true)
                if automation.sourceAutomationId != nil {
                    AutomationNotice(title: "Ayrı bir kurulum denemesi", message: "Bu, önceki kayıttan ayrı bir kurulum denemesidir. Önceki Kestirmeler otomasyonu otomatik değiştirilmedi.")
                }
                if automation.installStatus == .pendingUser && automation.status == .active {
                    AutomationAsyncButton(title: "Kuruluma devam et", enabled: !viewModel.isSubmitting) {
                        await viewModel.resumeSelectedAutomation()
                    }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("resumeSetupButton")
                }
                if automation.installStatus == .installed {
                    AutomationAsyncButton(title: "Test sonucunu bildir", enabled: !viewModel.isSubmitting && !viewModel.testInProgress) {
                        await viewModel.beginUserTest()
                    }.buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("beginUserTestButton")
                    Text("Kestirmeler'deki otomasyonun çalışmasını uygulama doğrudan doğrulayamıyor. Test sonucunu sen bildirebilirsin.")
                        .font(.subheadline).foregroundStyle(AutomationTheme.secondary)
                }
                if viewModel.testInProgress {
                    AutomationCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Sonucu sen mi gözledin?").font(.headline)
                            AutomationAsyncButton(title: "Çalıştı") { await viewModel.reportUserTest(worked: true) }
                                .buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("reportTestWorkedButton")
                            AutomationAsyncButton(title: "Çalışmadı") { await viewModel.reportUserTest(worked: false) }
                                .buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("reportTestFailedButton")
                            Button("Sonuç bildirmeden çık") { viewModel.cancelUserTest() }
                                .buttonStyle(AutomationSecondaryButtonStyle())
                        }
                    }
                }
                if let message = viewModel.activityMessage {
                    Text(message).font(.subheadline).foregroundStyle(AutomationTheme.secondary)
                }
                Text("Etkinlik geçmişi").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if viewModel.activities.isEmpty {
                    Text("Bu kayıt için henüz etkinlik yok.").foregroundStyle(AutomationTheme.secondary)
                } else {
                    ForEach(viewModel.activities) { event in
                        AutomationCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(activityTitle(event), systemImage: "clock").font(.subheadline.weight(.semibold))
                                Text(event.source == .userReported ? "Kaynak: kullanıcı bildirimi" : "Kaynak: uygulama işlemi")
                                    .font(.caption).foregroundStyle(AutomationTheme.secondary)
                                Text(event.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(AutomationTheme.secondary)
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }

                Text("Diğer işlemler").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if automation.installStatus == .installed {
                    AutomationAsyncButton(title: "Yeni kurulum olarak düzenle", enabled: !viewModel.isSubmitting) {
                        await viewModel.editSelectedAsNewSetup()
                        if viewModel.selectedAutomation == nil,
                           case .capturing(let text, let openedDraft, _) = viewModel.step,
                           text.isEmpty, openedDraft == draft {
                            onRevisionOpened()
                        }
                    }.buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("editAsNewSetupButton")
                    Text("Bu işlem eski otomasyonu Kestirmeler'de değiştirmez. Değişiklikleri onaylarsan ayrı bir kurulum kaydı oluşturulur.")
                        .font(.subheadline).foregroundStyle(AutomationTheme.secondary)
                }
                if automation.status == .active || automation.status == .paused {
                    AutomationAsyncButton(title: automation.status == .paused ? "Uygulamada yeniden etkinleştir" : "Uygulamada duraklat", enabled: !viewModel.isSubmitting) {
                        await viewModel.toggleLocalPause()
                    }.buttonStyle(AutomationSecondaryButtonStyle()).accessibilityIdentifier("toggleLocalPauseButton")
                }
                AutomationNotice(title: "Yalnızca uygulama kaydı değişir", message: "Bu düğme yalnız uygulamadaki kaydı değiştirir. Kestirmeler'de kurulu otomasyon varsa, onu kapatmak veya silmek için Kestirmeler > Otomasyon bölümünde ayrıca işlem yapmalısın.")
                Button("Bu kaydı uygulamadan sil", role: .destructive) { confirmLocalDelete = true }
                    .frame(maxWidth: .infinity, minHeight: 44).padding(.vertical, 8)
                    .disabled(viewModel.isSubmitting).accessibilityIdentifier("deleteLocalRecordButton")
                if let message = viewModel.lifecycleMessage {
                    Text(message).foregroundStyle(AutomationTheme.warning)
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(AutomationTheme.background)
        .accessibilityIdentifier("automationDetail")
        .alert("Yalnız uygulama kaydı silinsin mi?", isPresented: $confirmLocalDelete) {
            Button("Vazgeç", role: .cancel) {}
            Button("Kaydı sil", role: .destructive) {
                guard !sharedBusy.wrappedValue else { return }
                sharedBusy.wrappedValue = true
                Task {
                    defer { sharedBusy.wrappedValue = false }
                    await viewModel.deleteSelectedLocalRecord()
                }
            }
        } message: {
            Text("Kestirmeler'deki otomasyon veya kestirme silinmez. Varsa, onu Kestirmeler uygulamasından ayrıca silmelisin. Bekleyen kurulumun devam kaydı kaldırılır; işlem kimliği etkinlik geçmişinde kalabilir.")
        }
    }

    private var statusText: String {
        switch automation.installStatus {
        case .pendingUser: "Kurulum bekliyor"
        case .installed: "Kurulum kullanıcı tarafından bildirildi"
        case .failed: "Kurulum başarısız bildirildi"
        }
    }

    private var localStatusText: String {
        switch automation.status {
        case .active: "Uygulama kaydı etkin"
        case .paused: "Uygulamada duraklatıldı"
        case .draft: "Uygulama taslağı"
        case .archived: "Uygulamada arşivlendi"
        }
    }

    private func activityTitle(_ event: AutomationActivity) -> String {
        switch event.eventType {
        case .automationCreated: "Otomasyon kaydı oluşturuldu"
        case .setupHandoffOpened: "Kestirmeler açıldı"
        case .setupUserConfirmed: "Kurulum kullanıcı tarafından bildirildi"
        case .testRequested: "Test başlatma isteği kaydedildi"
        case .testUserPassed: "Kullanıcı testin başarılı olduğunu bildirdi"
        case .testUserFailed: "Kullanıcı testin başarısız olduğunu bildirdi"
        case .lifecycleChanged: "Uygulama içi durum değiştirildi"
        case .revisionCreated: "Yeni düzenleme sürümü oluşturuldu"
        }
    }
}
