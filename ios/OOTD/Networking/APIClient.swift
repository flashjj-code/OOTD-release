import Foundation

struct Health: Decodable {
    let ok: Bool
    let apiVersion: Int
    let port: Int

    var compatible: Bool { ok && apiVersion == 2 && (1...65535).contains(port) }
}

enum ServerAddress {
    static func parse(_ address: String) -> URL? {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let root = input.hasSuffix("/") ? String(input.dropLast()) : input
        let pattern = #"^https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+ts\.net(?::[0-9]{1,5})?$"#
        guard root.range(of: pattern, options: .regularExpression) != nil,
              let url = URL(string: root), let host = url.host, host.count <= 253 else { return nil }
        if !root.hasSuffix(".ts.net") {
            guard let port = url.port, (1...65535).contains(port) else { return nil }
        }
        return url
    }
}

struct APIClient {
    let base: URL

    init?(_ address: String) {
        guard let root = ServerAddress.parse(address) else { return nil }
        base = root
    }

    var serverKey: String {
        base.host! + (base.port.map { ":\($0)" } ?? "")
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: APIClientNoRedirect(), delegateQueue: nil)
    }()

    /// 只允许访问与本机服务同源地址，防止地址拼接把请求带去别的主机。
    func apiURL(_ path: String) throws -> URL {
        guard let url = URL(string: "/api/" + path, relativeTo: base)?.absoluteURL,
              url.scheme == base.scheme, url.host == base.host, url.port == base.port else {
            throw AppFailure.invalid
        }
        return url
    }

    func health() async throws -> Health {
        let url = try apiURL("health")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        let (data, response) = try await Self.session.data(for: request)
        guard response.url == url,
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AppFailure.network
        }
        return try JSONDecoder().decode(Health.self, from: data)
    }

    @discardableResult
    func request(_ path: String,
                 _ method: String = "GET",
                 body: Data? = nil,
                 contentType: String? = nil,
                 timeout: TimeInterval = 25) async throws -> Data {
        let url = try apiURL(path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        }
        let (data, response) = try await Self.session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard response.url == url, (200..<300).contains(code) else {
            throw AppFailure.network
        }
        return data
    }

    func read<T: Decodable>(_ path: String) async throws -> T {
        let data = try await request(path)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// 家里的服务只走直连，HTTP 重定向一律不跟。
private final class APIClientNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
