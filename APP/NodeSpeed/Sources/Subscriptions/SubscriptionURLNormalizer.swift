import Foundation

enum SubscriptionURLNormalizer {
    private static let shareLinkSchemes: Set<String> = [
        "vless", "vmess", "ss", "ssr", "trojan", "hysteria", "hysteria2", "hy2",
        "tuic", "anytls", "naive", "http2", "http3", "v2rayn", "clash", "shadowrocket"
    ]

    static func normalize(_ rawInput: String) throws -> NormalizedSubscriptionURL {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SubscriptionImportError.emptyURL
        }

        if let detectedShare = detectShareLinkScheme(trimmed) {
            throw SubscriptionImportError.shareLinkNotSupported(scheme: detectedShare)
        }

        guard trimmed.contains("://") else {
            throw SubscriptionImportError.unsupportedScheme("")
        }

        guard var components = URLComponents(string: trimmed) else {
            throw SubscriptionImportError.invalidURL
        }

        let scheme = (components.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "https" else {
            if shareLinkSchemes.contains(scheme) {
                throw SubscriptionImportError.shareLinkNotSupported(scheme: scheme)
            }
            throw SubscriptionImportError.unsupportedScheme(scheme)
        }

        guard let host = components.host, !host.isEmpty else {
            throw SubscriptionImportError.missingHost
        }

        components.scheme = scheme
        components.fragment = nil

        let segments = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        var didAppendSingBoxFormat = false

        if segments.count >= 2 && segments[segments.count - 2].lowercased() == "sub" {
            let updatedSegments = segments + ["sing-box"]
            components.path = "/" + updatedSegments.joined(separator: "/")
            didAppendSingBoxFormat = true
        } else if segments.count >= 3
                    && segments[segments.count - 3].lowercased() == "sub"
                    && components.path.hasSuffix("/") {
            components.path = "/" + segments.joined(separator: "/")
        }

        guard let fetchURL = components.url else {
            throw SubscriptionImportError.invalidURL
        }

        let masked = maskForDisplay(
            scheme: scheme,
            host: host,
            port: components.port,
            path: components.path
        )

        return NormalizedSubscriptionURL(
            inputURLString: trimmed,
            fetchURL: fetchURL,
            scheme: scheme,
            host: host,
            port: components.port,
            didAppendSingBoxFormat: didAppendSingBoxFormat,
            maskedURLDescription: masked
        )
    }

    static func looksLikeCleartextHTTP(_ rawInput: String) -> Bool {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("http://")
    }

    static func formatHostPort(host: String, port: Int?) -> String {
        let cleanHost: String
        if host.contains(":"), !(host.hasPrefix("[") && host.hasSuffix("]")) {
            cleanHost = "[\(host)]"
        } else {
            cleanHost = host
        }
        if let port {
            return "\(cleanHost):\(port)"
        }
        return cleanHost
    }

    static func maskForDisplay(url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let scheme = (components?.scheme ?? url.scheme ?? "https").lowercased()
        let host = components?.host ?? url.host ?? ""
        let port = components?.port ?? url.port
        let path = components?.path ?? url.path
        return maskForDisplay(scheme: scheme, host: host, port: port, path: path)
    }

    static func maskForDisplay(scheme: String, host: String, port: Int?, path: String) -> String {
        let authority = formatHostPort(host: host, port: port)
        let segments = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        if segments.count >= 3 && segments[segments.count - 3].lowercased() == "sub" {
            let prefix = segments.dropLast(3)
            let format = segments.last ?? "sing-box"
            let maskedSegments = Array(prefix) + ["sub", "••••••", format]
            return "\(scheme)://\(authority)/" + maskedSegments.joined(separator: "/")
        }

        if segments.count >= 2 && segments[segments.count - 2].lowercased() == "sub" {
            let prefix = segments.dropLast(2)
            let maskedSegments = Array(prefix) + ["sub", "••••••"]
            return "\(scheme)://\(authority)/" + maskedSegments.joined(separator: "/")
        }

        if segments.isEmpty {
            return "\(scheme)://\(authority)"
        }

        return "\(scheme)://\(authority)/…"
    }

    private static func detectShareLinkScheme(_ text: String) -> String? {
        guard let separatorRange = text.range(of: "://") else { return nil }
        let scheme = String(text[..<separatorRange.lowerBound]).lowercased()
        return shareLinkSchemes.contains(scheme) ? scheme : nil
    }
}
