import Foundation

/// Presentation only: the running app's main bundle is the only version source.
/// Development notes describe historical evidence, not this device's install state.
struct AccountReleasePresentation {
    let version: String
    let build: String

    init(info: [String: Any]? = Bundle.main.infoDictionary) {
        version = Self.metadata(info?["CFBundleShortVersionString"])
        build = Self.metadata(info?["CFBundleVersion"])
    }

    var versionLine: String { "Sürüm \(version) · Build \(build)" }

    private static func metadata(_ value: Any?) -> String {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 64,
              text.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
              }) else { return "bilinmiyor" }
        return text
    }

    struct ReleaseNote {
        let identifier: String
        let detail: String
        let evidence: String
    }

    static let historyScope =
        "Yerel geliştirme kayıtlarıdır; bu iPhone'daki kurulum veya çalışma durumunu göstermez."

    // Verified local release records; no online lookup or inferred installation.
    static let history = [
        ReleaseNote(identifier: "1.0.8 (13)",
                    detail: "Evden ayrılırken Wi-Fi kapatma ve hücresel veri açma isteğinin doğal Türkçe yazım çeşitleri için elle kurulum rehberi; başarısız Kestirmeler açılışı ve kayıt hatasında güvenli yeniden deneme. Otomatik ayar değiştirme yok.",
                    evidence: "Yerel kaynak ve sentetik testler; yeni sürümde fiziksel kabul doğrulanmadı."),
        ReleaseNote(identifier: "1.0.7 (12)",
                    detail: "Evden ayrılırken Wi-Fi ve hücresel veri için koşullu elle kurulum rehberi; cihaz desteği doğrulanmadı, hiçbir ayar değiştirilmedi. Eksik planlama uç noktası için açık uyarı.",
                    evidence: "Yerel kaynak testleri; fiziksel kabul doğrulanmadı."),
        ReleaseNote(identifier: "1.0.6 (11)",
                    detail: "Uygulama arka plana geçince sesli giriş isteği durdurulur; yeniden açıldığında yeni dokunuş gerekir.",
                    evidence: "Yerel kaynak testleri; fiziksel kabul doğrulanmadı."),
        ReleaseNote(identifier: "1.0.5 (10)",
                    detail: "Sürüm ve geliştirme geçmişi hesap ekranında; geçmiş açıklamalarında kontrast düzeltmesi.",
                    evidence: "Kaynak ve ayrı sentetik arayüz testleri; fiziksel kabul doğrulanmadı."),
        ReleaseNote(identifier: "1.0.4 (9)",
                    detail: "Pil yüzdesi açıklaması, 0–100 aralığı kontrolü ve geçersiz yanıt uyarısı.",
                    evidence: "Kaynak ve sentetik arayüz testleri; fiziksel kabul doğrulanmadı."),
        ReleaseNote(identifier: "1.0.3 (8)",
                    detail: "Büyük erişilebilirlik yazı boyutlarında bölüm seçimi; normal boyut tasarımı korundu.",
                    evidence: "Kaynak ve sentetik arayüz testleri; fiziksel kabul doğrulanmadı."),
        ReleaseNote(identifier: "1.0.2 (7)",
                    detail: "Önceki yerel ürün sürümü ve geri yüklenen ana ekran tasarımı.",
                    evidence: "Önceki fiziksel kurulum doğrulandı; gerçek kestirme çalıştırma kanıtı değildir.")
    ]
}
