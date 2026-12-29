import Foundation

public enum BackendURLConfiguration {
    // Both committed release build settings use this same HTTPS origin.
    private static let productionHost = "ai-shortcut-plan-api.onrender.com"

    private static func components(_ url: URL) -> URLComponents? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.fragment == nil, c.query == nil,
              c.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return c
    }

    static func isPlanURL(_ url: URL) -> Bool {
        components(url)?.percentEncodedPath == "/plan"
    }

    static func isAuthOrigin(_ url: URL) -> Bool {
        guard let c = components(url), c.scheme?.lowercased() == "https" else { return false }
        return c.percentEncodedPath.isEmpty || c.percentEncodedPath == "/"
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let a = components(lhs), let b = components(rhs),
              let scheme = a.scheme?.lowercased(), scheme == b.scheme?.lowercased(),
              a.host?.lowercased() == b.host?.lowercased() else { return false }
        let standardPort = scheme == "https" ? 443 : 80
        return (a.port ?? standardPort) == (b.port ?? standardPort)
    }

    static func sameEndpoint(_ lhs: URL, _ rhs: URL) -> Bool {
        guard sameOrigin(lhs, rhs), let a = components(lhs), let b = components(rhs) else { return false }
        return a.percentEncodedPath == b.percentEncodedPath
    }

    public static func resolve(buildValue: String?, debugOverride: String?, isDebug: Bool) -> URL? {
        let selectedValue = isDebug && !(debugOverride ?? "").isEmpty ? debugOverride : buildValue
        guard let raw = selectedValue, let url = URL(string: raw),
              isPlanURL(url), let c = components(url) else { return nil }
        if isDebug { return url }
        guard c.scheme?.lowercased() == "https", c.host?.lowercased() == productionHost,
              c.port == nil || c.port == 443 else { return nil }
        return url
    }

    /// An unavailable/mismatched auth origin disables account linking; it
    /// never replaces the approved plan endpoint or silently redirects proof.
    public static func resolveAuth(buildValue: String?, debugOverride: String?,
                                   isDebug: Bool, planURL: URL) -> URL? {
        let selectedValue = isDebug && !(debugOverride ?? "").isEmpty ? debugOverride : buildValue
        guard let raw = selectedValue, let url = URL(string: raw),
              isAuthOrigin(url), isPlanURL(planURL), sameOrigin(url, planURL),
              let c = components(url) else { return nil }
        if isDebug { return url }
        guard c.host?.lowercased() == productionHost, c.port == nil || c.port == 443 else { return nil }
        return url
    }
}
