// Phase 4C — `HTTPBackedPlanner`'ın domain-level hata durumları.
//
// `Planner` protokolü (Ports.swift) `.plan`, `.validationBlocked` ve
// `.notUnderstood` ayrımını taşır. Backend'in HTTP hata sözleşmesi
// (docs/api.md §8, Phase 4C eki)
// dört farklı durumu ayırt ediyor: istek hatası, doğrulama hatası,
// sağlayıcı (LLM) hatası, ve tamamen ulaşılamama. Bunları tek bir
// "Bir sorun oluştu" mesajına EZMEMEK için `HTTPBackedPlanner`, bu
// zengin tipi `lastError` üzerinden AYRICA raporlar. 422 + taslak/issue
// geldiğinde kullanıcıya bloke plan ekranı gösterilir; diğer hatalar
// hâlâ bu domain sonucunda tutulur.
import Foundation

public enum PlannerError: Sendable, Equatable, Error {
    /// HTTP 400 — istek gövdesi/şeması geçersiz (istemci hatası).
    case invalidRequest(message: String)
    /// HTTP 422 — semantik olarak eksiksiz bir plan ama Schema/
    /// Capability/Permission/Safety zincirinden geçemedi.
    case validationFailed(issues: [String])
    /// HTTP 502 — LLM sağlayıcısı ağ/JSON hatasıyla başarısız oldu
    /// (bkz. src/nlu/types.ts "provider_error" — `not_understood` ile
    /// KARIŞTIRILMAZ, sağlayıcı hiç çalışamadı).
    case providerUnavailable(message: String)
    /// Ağ zaman aşımı, beklenmeyen bir HTTP durumu, ya da sunucuya hiç
    /// ulaşılamaması.
    case plannerUnreachable(message: String)
    /// Exact locally recognized request; no executable plan or server call.
    case manualNetworkSetupRequired
    case requestTimedOut
    case serverUnavailable(status: Int)
}

/// Finite Turkish grammar for a conditional manual guide, never a plan.
/// It accepts only an explicit home-departure clause and exactly two
/// affirmative actions (Wi-Fi off, mobile data on), in either order.
/// Unknown words, different triggers, negation, extra actions and
/// conditions stay with the ordinary planner. No fuzzy matching.
public enum ManualNetworkSetupGuidance {
    private static let departures = [
        "evden çıktığımda", "evden çıkınca", "evden çıktığım zaman",
        "evden çıkarken", "evden ayrıldığımda", "evden ayrılınca",
        "evden ayrıldığım zaman", "evden ayrılırken",
        "evden dışarı çıktığımda", "evden dışarı çıkınca",
        "evimden çıktığımda", "evimden çıkınca", "evimden çıktığım zaman",
        "evimden çıkarken", "evimden ayrıldığımda", "evimden ayrılınca",
        "evimden ayrıldığım zaman", "evimden ayrılırken",
        "evimden dışarı çıktığımda", "evimden dışarı çıkınca",
        "evimin dışına çıktığımda", "evimin dışına çıkınca",
    ]

    // Turkish lowercasing turns all-caps WIFI into wıfı; recognize those
    // exact Wi-Fi spellings without folding any other Turkish words.
    private static let wifi = ["wifi", "wi-fi", "wıfı", "wı-fı"].flatMap { noun in
        ["", "'ı", "'i", "'yi", "'yı", "ı", "i", "yi", "yı"].map { noun + $0 }
    }
    private static let mobile = [
        "hücreseli", "hürceseli", // Explicit observed device typo only.
        "hücresel veri", "hücresel veriyi", "mobil veri", "mobil veriyi",
        "mobil internet", "mobil interneti",
    ]
    private static let clauseSeparators = [" ", ", ", ","]

    static func matches(_ input: String) -> Bool {
        // Reject unusually long inputs instead of trying to extract a
        // recognizable substring from an arbitrary instruction.
        guard input.utf8.count <= 512 else { return false }
        var text = input.precomposedStringWithCanonicalMapping
            .lowercased(with: Locale(identifier: "tr_TR"))
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "‑", with: "-")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let asksQuestion = text.last == "?"
        if text.last == "." || asksQuestion { text.removeLast() }

        // Only these complete polite planning suffixes are consumed.
        // Keep a bare question distinct from a positive request.
        var planningSuffix = false
        for phrase in ["planlar mısın", "planlayabilir misin"] {
            for separator in [", ", ",", " "] where !planningSuffix {
                let suffix = separator + phrase
                if text.hasSuffix(suffix) {
                    text.removeLast(suffix.count)
                    planningSuffix = true
                }
            }
        }

        for trigger in departures {
            for separator in clauseSeparators {
                let prefix = trigger + separator
                if text.hasPrefix(prefix),
                   matchesActions(String(text.dropFirst(prefix.count)),
                                  allowPlain: !asksQuestion || planningSuffix,
                                  allowPolite: !planningSuffix) { return true }
                let suffix = separator + trigger
                if text.hasSuffix(suffix),
                   matchesActions(String(text.dropLast(suffix.count)),
                                  allowPlain: !asksQuestion || planningSuffix,
                                  allowPolite: !planningSuffix) { return true }
            }
        }
        return false
    }

    private static func matchesActions(_ text: String, allowPlain: Bool, allowPolite: Bool) -> Bool {
        // A participial first action takes only whitespace. An explicit
        // affirmative command or requested state may also be joined by
        // "ve" or a comma. Multiword verbs are complete forms, not keywords.
        let joins = [" ", " ve ", ", ", ","]
        return matchesPair(text, firstTargets: wifi, firstForms: [
            ("kapat", joins), ("kapansın", joins), ("devre dışı bırak", joins),
            ("kapatıp", [" "]), ("devre dışı bırakıp", [" "]),
        ], secondTargets: mobile,
           finalForms: (allowPlain ? ["aç", "açılsın", "etkinleştir"] : []) +
                       (allowPolite ? ["açar mısın", "açabilir misin",
                                        "etkinleştirir misin", "etkinleştirebilir misin"] : []))
        || matchesPair(text, firstTargets: mobile, firstForms: [
            ("aç", joins), ("açılsın", joins), ("etkinleştir", joins),
            ("açıp", [" "]), ("etkinleştirip", [" "]),
        ], secondTargets: wifi,
           finalForms: (allowPlain ? ["kapat", "kapansın", "devre dışı bırak"] : []) +
                       (allowPolite ? ["kapatır mısın", "kapatabilir misin",
                                        "devre dışı bırakır mısın", "devre dışı bırakabilir misin"] : []))
    }

    private static func matchesPair(
        _ text: String, firstTargets: [String], firstForms: [(String, [String])],
        secondTargets: [String], finalForms: [String]
    ) -> Bool {
        for target in firstTargets {
            for (verb, separators) in firstForms {
                for separator in separators {
                    let prefix = "\(target) \(verb)\(separator)"
                    guard text.hasPrefix(prefix) else { continue }
                    let remainder = String(text.dropFirst(prefix.count))
                    for second in secondTargets {
                        for final in finalForms where remainder == "\(second) \(final)" {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    public static let title = "Elle kurulum bilgisi"
    public static let message = "Kestirmeler > Otomasyon > Ayrılma bölümünde evini kendin seç. Eylemler listesinde varsa Wi-Fi kapalı ve hücresel veri açık olarak ayarla; yoksa bu kuruluma devam etme. Otomasyonu yalnızca kendin inceleyip etkinleştir. Bu iki eylemin cihazındaki desteği doğrulanmadı. Hiçbir ayar değiştirilmedi."
}
