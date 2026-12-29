// Phase 4D-1 — ilk ekran (docs/ mockup: "Bugün neyi otomatikleştirelim?").
//
// Ses dökümü mevcut yazılı planner akışına girer; otomatik gönderilmez.
//
// Phase 5A İş 0 — "Otomasyonlarım" listesi eklendi. Kaynak
// `viewModel.automations` → `AutomationRepository.list()` — bu View
// kendi kopyasını TUTMAZ, her görünüşte `refreshAutomations()` ile
// yeniden okur (bkz. docs/phase5a-e2e-validation-plan.md Test 3:
// uygulama kapat/aç sonrası kalıcılığın GÖRÜNÜR kanıtı budur).

import AutomationCore
import SwiftUI
#if os(iOS)
import AuthenticationServices
#endif

struct HomeView: View {
    @ObservedObject var viewModel: BuilderViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Binding var text: String
    @Binding var section: AutomationHomeSection
    @State private var showingAccount = false
    @FocusState private var inputFocused: Bool
    @State private var showingDeletionConfirmation = false
    #if os(iOS)
    @StateObject private var voice = VoiceInputController()
    @StateObject private var voiceIntent = AutomationVoiceIntentGate()
    #endif

    private static let chips: [(label: String, hint: String)] = [
        ("🚗 Arabam", "Arabadan inince "),
        ("💬 Mesajlar", "Mesaj gelince "),
        ("🔋 Telefon", "Pil yüzde "),
        ("📍 Konum", "Eve gelince "),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle").foregroundStyle(AutomationTheme.accent).accessibilityHidden(true)
                Text("AI Kestirme").font(.headline).lineLimit(1)
                Spacer()
                Button {
                    retireVoiceIntent()
                    showingAccount = true
                } label: {
                    Image(systemName: "person.crop.circle").font(.system(size: 24))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hesap ve ayarlar")
                .accessibilityIdentifier("accountButton")
            }.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    switch section {
                    case .start: startContent
                    case .automations: libraryContent
                    case .templates: templatesContent
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 24).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { sectionBar }
            .id(section) // Changing destinations starts at the top without losing the root-owned input.
        }
        .background(AutomationTheme.background)
        .task { await viewModel.refreshAutomations() }
        #if os(iOS)
        .onReceive(voice.$transcript) { transcript in
            if !transcript.isEmpty { text = transcript }
        }
        .onAppear { voiceIntent.appear(scenePhase: scenePhase) }
        .onDisappear { voiceIntent.disappear(); voice.stop() }
        .onChange(of: scenePhase) { phase in
            if voiceIntent.sceneChanged(phase, recording: voice.isRecording) { voice.stop() }
        }
        #endif
        .sheet(isPresented: $showingAccount) { accountSheet.tint(AutomationTheme.accent) }
    }

    private var startContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Bir cümleyle başla.")
                .font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text("Ne yapmak istediğini yaz veya söyle.").foregroundStyle(AutomationTheme.secondary)

            if case .capturing(_, let existingDraft, _) = viewModel.step, existingDraft != nil {
                AutomationNotice(title: "Taslağın korunuyor", message: "Neyi değiştirmek istediğini yaz. Mevcut Kestirmeler kurulumu olduğu gibi kalır.")
                    .accessibilityIdentifier("revisionHint")
            }

            AutomationCard {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 12) {
                        TextField("Ne yapmak istediğini yaz…", text: $text, axis: .vertical)
                            .textFieldStyle(.plain).font(.title3)
                            .focused($inputFocused)
                            .lineLimit(3...6)
                            .accessibilityIdentifier("promptField")
                            .onSubmit(send)
                            .disabled(viewModel.isSubmitting)
                        #if os(iOS)
                        Button {
                            if voice.isRecording { retireVoiceIntent() }
                            else if !viewModel.isSubmitting,
                                    let ticket = voiceIntent.begin(section: section, accountOpen: showingAccount) {
                                Task { @MainActor in
                                    defer { voiceIntent.complete(ticket) }
                                    let valid: @MainActor () -> Bool = {
                                        voiceIntent.accepts(ticket, section: section, accountOpen: showingAccount)
                                            && !viewModel.isSubmitting
                                    }
                                    guard valid(), voiceIntent.beginPermission(ticket, section: section, accountOpen: showingAccount) else { return }
                                    let canCapture: @MainActor () -> Bool = {
                                        voiceIntent.canStartCapture(ticket, section: section, accountOpen: showingAccount)
                                            && !viewModel.isSubmitting
                                    }
                                    await voice.start(intentIsCurrent: valid, captureIsAllowed: canCapture)
                                }
                            }
                        } label: {
                            Image(systemName: voice.isRecording ? "stop.fill" : "mic.fill")
                                .frame(width: 44, height: 44)
                                .background(AutomationTheme.accentSoft, in: Circle())
                        }
                        .buttonStyle(.plain).foregroundStyle(AutomationTheme.accent)
                        .disabled(viewModel.isSubmitting)
                        .accessibilityLabel(voice.isRecording ? "Ses kaydını durdur" : "Sesle yaz")
                        .accessibilityIdentifier("micButton")
                        #endif
                    }
                    #if os(iOS)
                    if voice.isRecording {
                        Label("Dinliyorum… Metni kontrol edip gönder.", systemImage: "waveform")
                            .font(.subheadline).foregroundStyle(AutomationTheme.accent)
                            .accessibilityIdentifier("voiceListeningStatus")
                    }
                    if let message = voice.message {
                        Text(message).font(.subheadline).foregroundStyle(AutomationTheme.secondary)
                            .accessibilityIdentifier("voiceMessage")
                    }
                    #endif
                    Button(action: send) {
                        HStack {
                            Text(viewModel.isSubmitting ? "Plan hazırlanıyor…" : "Planı hazırla")
                            Spacer(minLength: 8)
                            if viewModel.isSubmitting { ProgressView().tint(AutomationTheme.onAccent) }
                            else { Image(systemName: "arrow.right").accessibilityHidden(true) }
                        }
                    }
                    .buttonStyle(AutomationPrimaryButtonStyle())
                    .accessibilityIdentifier("sendButton")
                    .disabled(viewModel.isSubmitting || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if viewModel.isSubmitting {
                Text("İsteğin işleniyor. Tekrar göndermene gerek yok.")
                    .font(.subheadline).foregroundStyle(AutomationTheme.secondary)
                    .accessibilityIdentifier("planningProgress")
            }
            if case .capturing(_, _, let notUnderstood) = viewModel.step, notUnderstood {
                AutomationNotice(title: viewModel.plannerFailure == .manualNetworkSetupRequired ? ManualNetworkSetupGuidance.title : "Plan hazırlanamadı", message: plannerFailureMessage, warning: true)
                    .accessibilityIdentifier("notUnderstoodNote")
            }

            if viewModel.notificationStarterAvailable {
                Text("Bir örnekle dene").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                notificationTemplate
            }
            DisclosureGroup("Diğer başlangıç fikirleri") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 10) {
                    ForEach(Self.chips, id: \.label) { chip in
                        Button(chip.label) { text = chip.hint }
                            .buttonStyle(AutomationSecondaryButtonStyle())
                            .disabled(viewModel.isSubmitting)
                    }
                }.padding(.top, 12)
                Text("Bunlar başlangıç fikirleri. Destek ve kurulum yöntemi plan hazırlanırken kontrol edilir.")
                    .font(.caption).foregroundStyle(AutomationTheme.secondary).padding(.top, 8)
            }.tint(AutomationTheme.accent)

            if !viewModel.automations.isEmpty {
                HStack {
                    Text("Otomasyonlarım").font(.title3.weight(.semibold))
                        .accessibilityIdentifier("automationsListTitle").accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Tümü") { selectSection(.automations) }
                        .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("allAutomationsButton")
                }
                ForEach(Array(viewModel.automations.prefix(3))) { automation in automationRow(automation) }
            }
        }
    }

    private var startButtonTitle: String {
        if case .capturing(_, let draft, _) = viewModel.step, draft != nil { return "Taslağına dön" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Yeni otomasyon" : "İsteğine dön"
    }

    private var libraryContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Otomasyonlarım").font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text("Kurulumlarını ve bildirdiğin test sonuçlarını burada bulabilirsin.").foregroundStyle(AutomationTheme.secondary)
            Button { selectSection(.start) } label: { Label(startButtonTitle, systemImage: "plus") }
                .buttonStyle(AutomationPrimaryButtonStyle()).accessibilityIdentifier("newAutomationButton")
            if viewModel.automations.isEmpty {
                AutomationNotice(title: "İlk otomasyonunla başlayalım", message: "Ne yapmak istediğini bir cümleyle anlat. Kurulum adımlarını birlikte tamamlayalım.")
            } else {
                ForEach(viewModel.automations) { automation in automationRow(automation) }
            }
        }
    }

    private var templatesContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Şablonlar").font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text("Bir örnek seç, sonra isteğini kendine göre düzenle.").foregroundStyle(AutomationTheme.secondary)
            if viewModel.notificationStarterAvailable { notificationTemplate }
            else { AutomationNotice(title: "Hazır şablon bulunmuyor", message: "Başla bölümünden ne yapmak istediğini yazabilirsin.") }
            AutomationNotice(title: "Son adımlar Kestirmeler’de", message: "Şablon seçmek otomasyon kurmaz. Gereken ekleme ve koşul bağlama adımlarını seninle paylaşacağız.")
        }
    }

    private var notificationTemplate: some View {
        Button {
            text = "Pil yüzde 20'ye düşünce bana haber ver"
            selectSection(.start)
        } label: {
            AutomationCard {
                HStack(spacing: 16) {
                    Image(systemName: "battery.25percent").font(.title2).foregroundStyle(AutomationTheme.accent)
                        .frame(width: 44, height: 44).background(AutomationTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Pil hatırlatıcısı").font(.headline)
                        Text("Kestirmeler’de rehberli kurulum").font(.caption).foregroundStyle(AutomationTheme.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").foregroundStyle(AutomationTheme.secondary).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain).disabled(viewModel.isSubmitting)
        .accessibilityIdentifier("batteryNotificationTemplateButton")
        .accessibilityHint("İsteği doldurur; otomasyonu oluşturmaz.")
    }

    private func automationRow(_ automation: Automation) -> some View {
        Button { viewModel.showAutomation(automation) } label: {
            AutomationCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(automation.name).font(.headline)
                        Text(triggerLabel(for: automation.trigger)).font(.subheadline).foregroundStyle(AutomationTheme.secondary)
                        AutomationBadge(text: AutomationStatusPresentation.installation(automation.installStatus), warning: automation.installStatus != .installed)
                        if automation.status != .active {
                            Text(AutomationStatusPresentation.local(automation.status)).font(.caption).foregroundStyle(AutomationTheme.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").foregroundStyle(AutomationTheme.secondary).accessibilityHidden(true)
                }
            }
        }.buttonStyle(.plain).accessibilityIdentifier("automationRow-\(automation.id)")
    }

    // A section change can hide the capture UI. Never keep speech recording
    // or keyboard focus alive when leaving it, including the Tümü shortcut.
    private func retireVoiceIntent() {
        #if os(iOS)
        voiceIntent.retire()
        voice.stop()
        #endif
    }

    private func selectSection(_ item: AutomationHomeSection) {
        retireVoiceIntent()
        inputFocused = false
        section = item
    }

    @ViewBuilder private var sectionBar: some View {
        if AutomationHomeTabLayout.usesNativeMenu(dynamicTypeSize) {
            accessibleSectionBar
        } else {
            standardSectionBar
        }
    }

    // Opening a native menu can obscure capture without choosing a section;
    // unlike an ordinary tab tap, that open does not retire voice intent.
    private var accessibleMenuDisabled: Bool {
        #if os(iOS)
        return AutomationHomeTabLayout.menuIsDisabled(isSubmitting: viewModel.isSubmitting,
            voicePending: voiceIntent.hasPendingIntent, voiceRecording: voice.isRecording)
        #else
        return AutomationHomeTabLayout.menuIsDisabled(isSubmitting: viewModel.isSubmitting,
            voicePending: false, voiceRecording: false)
        #endif
    }

    // At accessibility sizes use a single native menu: the selected section
    // has a scalable, wrapping label, and all three destinations are available
    // without precisely positioning horizontally clipped tabs.
    private var accessibleSectionBar: some View {
        Menu {
            ForEach(AutomationHomeSection.allCases) { item in
                Button { selectSection(item) } label: {
                    Label(item.title, systemImage: section == item ? "checkmark" : item.symbol)
                }
                .accessibilityIdentifier("homeTab-\(item.rawValue)")
                .accessibilityAddTraits(section == item ? [.isSelected] : [])
            }
        } label: {
            HStack(spacing: 8) {
                Text(section.title).font(.headline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.body).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .contentShape(Rectangle())
            .foregroundStyle(AutomationTheme.accent)
            .background(AutomationTheme.accentSoft, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain).disabled(accessibleMenuDisabled)
        .accessibilityIdentifier("homeSectionMenu")
        .accessibilityLabel("Bölüm seç")
        .accessibilityValue(section.title)
        .accessibilityHint("Üç bölümün seçeneklerini açar.")
        .padding(8).background(AutomationTheme.surface, in: RoundedRectangle(cornerRadius: 25))
        .overlay(RoundedRectangle(cornerRadius: 25).stroke(AutomationTheme.border, lineWidth: 1))
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
        .background(AutomationTheme.background)
    }

    private var standardSectionBar: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(AutomationHomeSection.allCases) { item in
                Button {
                    selectSection(item)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: item.symbol).font(.title3)
                        Text(item.title).font(.caption2.weight(section == item ? .semibold : .regular))
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, minHeight: 48).padding(.vertical, 6)
                        .foregroundStyle(section == item ? AutomationTheme.accent : AutomationTheme.secondary)
                        .background(section == item ? AutomationTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 18))
                }.buttonStyle(.plain).disabled(viewModel.isSubmitting)
                    .accessibilityIdentifier("homeTab-\(item.rawValue)")
                    .accessibilityAddTraits(section == item ? [.isSelected] : [])
            }
        }.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(8).background(AutomationTheme.surface, in: RoundedRectangle(cornerRadius: 25))
            .overlay(RoundedRectangle(cornerRadius: 25).stroke(AutomationTheme.border, lineWidth: 1))
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
            .background(AutomationTheme.background)
    }

    private var accountSheet: some View {
        NavigationStack {
            ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch viewModel.accountState {
                case .guest:
                    if viewModel.accountCreationPending {
                        Text("Yeni Hesap Oluştur").font(.headline)
                        Text("Bu Apple hesabıyla ilişkili bir AI Kestirme hesabı bulunamadı. Devam etmek için yeni bir hesap oluşturabilirsin.")
                        Button("Yeni Hesap Oluştur") { Task { await viewModel.confirmAccountCreation() } }
                            .disabled(viewModel.accountBusy)
                            .accessibilityIdentifier("confirmAccountCreation")
                        Button("Vazgeç") { Task { await viewModel.cancelAccountCreation() } }
                            .disabled(viewModel.accountBusy)
                            .accessibilityIdentifier("cancelAccountCreation")
                    } else {
                    Text("Hesapsız kullanıyorsun")
                        .font(.headline)
                    Text(viewModel.accountLinkAvailable
                         ? "Otomasyonların bu iPhone'da kalır. İstersen Apple hesabını bağlayabilirsin."
                         : "Otomasyonların bu iPhone'da kalır. Apple ile hesap bağlama için güvenli sunucu bağlantısı henüz ayarlanmadı.")
                    #if os(iOS)
                    if viewModel.accountLinkAvailable {
                        AppleAccountButton {
                            Task { await viewModel.linkAccount() }
                        }
                        .frame(height: 50)
                        .disabled(viewModel.accountBusy)
                        .accessibilityIdentifier("appleSignInButton")
                    }
                    #endif
                    }
                case .linked:
                    Text("Apple hesabı bağlı")
                        .font(.headline)
                    Text("Bu bağlantı otomasyonlarını buluta taşımaz.")
                    Button("Hesap bağlantısını kaldır") {
                        Task { await viewModel.unlinkAccount() }
                    }
                    Button("Hesabımı Sil", role: .destructive) { showingDeletionConfirmation = true }
                        .disabled(viewModel.accountBusy)
                        .accessibilityIdentifier("deleteAccountButton")
                case .expired:
                    Text("Hesap bağlantısı doğrulanamadı")
                        .font(.headline)
                    Text("Otomasyonların bu iPhone'da kalır ve hesapsız kullanmaya devam edebilirsin.")
                    Button("Hesap bağlantısını kaldır") {
                        Task { await viewModel.unlinkAccount() }
                    }
                case .validationUnavailable:
                    Text("Hesap şu an doğrulanamıyor")
                        .font(.headline)
                    Text("Bağlantın veya sunucu geçici olarak kullanılamıyor. Otomasyonların bu iPhone'da kalır; hesabın kapatılmış sayılmaz.")
                    Button("Yeniden dene") { Task { await viewModel.restoreAccount() } }
                case .migrationRequired:
                    Text("Apple hesabı aktarım gerektiriyor")
                        .font(.headline)
                    Text("Bu hesap geçişini henüz desteklemiyoruz. Otomasyonların bu iPhone'da kalır.")
                }
                if viewModel.accountBusy {
                    ProgressView("Hesap işlemi sürüyor…")
                        .accessibilityIdentifier("accountOperationProgress")
                }
                if let message = viewModel.accountMessage {
                    Text(message)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("accountMessage")
                }
                Divider()
                accountReleaseSection
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            }
            .navigationTitle("Hesap")
            .confirmationDialog("AI Kestirme hesabını silmek üzeresin", isPresented: $showingDeletionConfirmation, titleVisibility: .visible) {
                Button("Hesabımı Sil", role: .destructive) { Task { await viewModel.deleteAccount() } }
                    .accessibilityIdentifier("confirmDeleteAccountButton")
                Button("Vazgeç", role: .cancel) {}
                    .accessibilityIdentifier("cancelDeleteAccountButton")
            } message: {
                Text("Hesabın ve sunucudaki tüm oturumların silinecek. Bu iPhone'daki otomasyonların ve iOS Kestirmeler'deki kestirmelerin silinmeyecek. Devam etmek için Apple hesabınla yeniden doğrulama gerekir.")
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Bitti") { showingAccount = false }
                }
            }
        }
    }

    private var accountReleaseSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Uygulama bilgisi").font(.headline)
            Text(AccountReleasePresentation().versionLine)
                .accessibilityIdentifier("accountAppVersion")
            DisclosureGroup("Sürüm geçmişi") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(AccountReleasePresentation.historyScope)
                        .font(.caption)
                        .foregroundStyle(AutomationTheme.secondary)
                    ForEach(AccountReleasePresentation.history, id: \.identifier) { note in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.identifier).font(.subheadline.weight(.semibold))
                            Text(note.detail)
                            Text(note.evidence).font(.caption).foregroundStyle(AutomationTheme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 8)
            }
            .accessibilityIdentifier("accountReleaseHistory")
        }
    }

    private func triggerLabel(for trigger: TriggerDTO) -> String {
        return viewModel.triggerSummary(for: DraftAutomationPlan(name: "", trigger: trigger, steps: []))
    }

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !viewModel.isSubmitting, !trimmed.isEmpty else { return }
        retireVoiceIntent()
        inputFocused = false
        viewModel.updateText(trimmed)
        Task { await viewModel.submit() }
    }

    private var plannerFailureMessage: String {
        switch viewModel.plannerFailure {
        case .invalidRequest:
            return "Plan isteği geçersiz. Lütfen uygulamayı güncelle."
        case .validationFailed:
            return "Bu plan doğrulanamadı. Lütfen isteği gözden geçir."
        case .providerUnavailable:
            return "Planlama servisi şu anda kullanılamıyor. Biraz sonra tekrar dene."
        case .plannerUnreachable:
            return "Plan sunucusuna bağlanılamadı. İnternet bağlantını kontrol edip tekrar dene. Yerel geliştirme sunucusu kullanıyorsan ağ ve sertifika ayarını da kontrol et."
        case .manualNetworkSetupRequired:
            return ManualNetworkSetupGuidance.message
        case .requestTimedOut:
            return "Plan isteği zaman aşımına uğradı. Otomatik tekrar gönderilmedi; yeniden denemek için Gönder'e bas."
        case .serverUnavailable(let status):
            return PlanHTTPStatusMessage.localized(status)
        case nil:
            return "Anlayamadım, başka türlü ifade eder misin?"
        }
    }
}

#if os(iOS)
private struct AppleAccountButton: UIViewRepresentable {
    let action: () -> Void

    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(type: .signIn, style: .black)
        button.addTarget(context.coordinator, action: #selector(Coordinator.tap), for: .touchUpInside)
        return button
    }

    func updateUIView(_ uiView: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.action = action
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func tap() { action() }
    }
}
#endif
