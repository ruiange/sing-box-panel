import Foundation

protocol SubscriptionFetching: Sendable {
    func fetch(from url: URL) async throws -> Data
}

final class URLSessionSubscriptionFetcher: SubscriptionFetching, @unchecked Sendable {
    private static let maxResponseBytes = 2 * 1024 * 1024

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func fetch(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json, text/plain;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue("NodeSpeed/0.1", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            if urlError.code == .cancelled {
                throw CancellationError()
            }
            throw SubscriptionImportError.networkFailed(message: Self.sanitizedMessage(for: urlError.code))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SubscriptionImportError.networkFailed(message: "连接订阅服务器失败，请检查网络环境后重试")
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw SubscriptionImportError.networkFailed(message: "订阅服务器未返回有效的 HTTP 响应")
        }

        switch httpResponse.statusCode {
        case 200...299:
            guard data.count <= Self.maxResponseBytes else {
                throw SubscriptionImportError.responseTooLarge
            }
            if let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
               contentType.contains("text/html") {
                throw SubscriptionImportError.htmlResponse
            }
            return data
        case 404:
            throw SubscriptionImportError.subscriptionNotFoundOrDisabled
        case 503:
            throw SubscriptionImportError.serviceUnavailable
        case 401, 403:
            throw SubscriptionImportError.unauthorized(statusCode: httpResponse.statusCode)
        default:
            throw SubscriptionImportError.httpError(statusCode: httpResponse.statusCode)
        }
    }

    /// Maps URLError codes to fixed Chinese descriptions so raw failing URLs (containing tokens) never leak.
    private static func sanitizedMessage(for code: URLError.Code) -> String {
        switch code {
        case .timedOut:
            return "连接订阅服务器超时，请检查主机地址、端口和防火墙"
        case .cannotFindHost, .dnsLookupFailed:
            return "无法解析订阅服务器域名，请检查地址是否正确"
        case .cannotConnectToHost:
            return "无法连接到订阅服务器，请检查服务是否启动及端口是否放行"
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "网络连接不可用或请求中途断开，请检查网络后重试"
        case .serverCertificateUntrusted,
             .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .secureConnectionFailed,
             .clientCertificateRejected:
            return "HTTPS 证书校验失败，请检查面板域名证书配置"
        case .appTransportSecurityRequiresSecureConnection:
            return "系统安全策略拦截了明文 HTTP 订阅请求，请检查应用的网络传输配置"
        case .badServerResponse, .zeroByteResource, .cannotDecodeRawData, .cannotDecodeContentData:
            return "订阅服务器返回了异常响应，请稍后重试"
        default:
            return "请求订阅失败（网络错误码 \(code.rawValue)）"
        }
    }
}
