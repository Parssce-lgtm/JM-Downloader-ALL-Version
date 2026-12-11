import Foundation

struct ImageHTTPError: Error, LocalizedError {
    let status: Int
    var errorDescription: String? { String(format: tr("图片服务器返回 HTTP %ld，可用图片线路已尝试，进度已保留。"), status) }
}

// PicACG now returns legacy storage routes and transformed-image routes.
// Route compatibility follows the public PicACG client protocol (see THIRD_PARTY_NOTICES).
// Never forward account tokens/cookies to media hosts, or replace arbitrary custom hosts.
enum MediaRequest {
    static let storageHosts = ["storage-b.picacomic.com", "s3.picacomic.com", "storage1.diwodiwo.xyz", "storage.tipatipa.xyz"]
    static let imageHosts = ["img.picacomic.com", "img.diwodiwo.xyz", "img.tipatipa.xyz"]
    static func imageHost(for host: String) -> String? {
        for domain in ["picacomic.com", "diwodiwo.xyz", "tipatipa.xyz"] {
            if ["storage-b", "s3", "storage1", "storage"].contains(where: { host == $0 + "." + domain }) {
                return "img." + domain
            }
        }
        return nil
    }
    static func picaURLs(_ original: URL) -> [URL] {
        guard var parts = URLComponents(url: original, resolvingAgainstBaseURL: false),
              parts.scheme == "https", let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil else { return [original] }
        var path = parts.percentEncodedPath
        while path.hasPrefix("/static/static/") { path = String(path.dropFirst(7)) }
        var alternatives: [String] = []
        if let imageHost = imageHost(for: host) {
            if path.hasPrefix("/static/tobeimg/") {
                parts.host = imageHost; path = String(path.dropFirst("/static/tobeimg".count))
                alternatives = imageHosts
            } else {
                if path.hasPrefix("/static/tobs/") { path = "/static/" + path.dropFirst("/static/tobs/".count) }
                alternatives = storageHosts
            }
        } else if imageHosts.contains(host) { alternatives = imageHosts }
        parts.percentEncodedPath = path
        var result = [parts.url ?? original]
        for candidate in alternatives where candidate != parts.host {
            parts.host = candidate
            if let url = parts.url, !result.contains(url) { result.append(url) }
        }
        return result
    }
    static func urls(for original: URL, platform: ComicPlatform, preferences: Preferences) -> [URL] {
        if platform == .picacg { return picaURLs(original) }
        guard var parts = URLComponents(url: original, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.path.hasPrefix("/media/photos/") || parts.path.hasPrefix("/media/albums/"),
              let configured = try? Validation.hosts(preferences.effectiveImageDomain),
              let standard = try? Validation.hosts(Preferences.defaultImageDomain),
              let host = parts.host, configured.contains(host) || standard.contains(host) else { return [original] }
        return configured.compactMap { host in
            parts.host = host
            return parts.url
        }
    }

    static func make(url: URL, platform: ComicPlatform, preferences: Preferences) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 10
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if platform == .picacg {
            request.setValue("okhttp/3.8.1", forHTTPHeaderField: "User-Agent")
        } else {
            request.setValue("com.JMComic3.app", forHTTPHeaderField: "X-Requested-With")
            request.setValue("https://\((try? Validation.hosts(preferences.effectiveJMDomains).first) ?? "www.cdnhjk.net")", forHTTPHeaderField: "Referer")
        }
        return request
    }
    static func canRetry(_ error: Error) -> Bool {
        if let network = error as? URLError {
            return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost].contains(network.code)
        }
        guard let http = error as? ImageHTTPError else { return false }
        return [0, 404].contains(http.status) || RouteHealth.retryableHTTP(http.status)
    }
}

actor MediaLoader {
    static let shared = MediaLoader()

    private struct Pool: Hashable {
        let platform: ComicPlatform
        let hosts: [String]
        let proxy: String
        let port: Int
    }

    private struct SessionOptions: Equatable {
        let proxy: String
        let port: Int
        let concurrency: Int
    }

    private var health: [Pool: RouteHealth] = [:]
    private let injectedSession: URLSession?
    private var managedSession: (options: SessionOptions, session: URLSession)?

    init(session: URLSession? = nil) { self.injectedSession = session }

    private func session(for preferences: Preferences) throws -> URLSession {
        if let injectedSession { return injectedSession }
        let options = SessionOptions(proxy: preferences.proxyHost, port: preferences.proxyPort, concurrency: preferences.concurrency)
        if let managedSession, managedSession.options == options { return managedSession.session }
        let config = URLSessionConfiguration.ephemeral
        try NetworkConfiguration.apply(preferences, to: config)
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        managedSession?.session.finishTasksAndInvalidate()
        managedSession = (options, session)
        return session
    }

    func load<Value: Sendable>(_ url: URL, platform: ComicPlatform, preferences: Preferences,
                               decode: @Sendable (Data) throws -> Value) async throws -> Value {
        let urls = MediaRequest.urls(for: url, platform: platform, preferences: preferences)
        let hosts = urls.compactMap(\.host)
        guard !hosts.isEmpty else { throw URLError(.badURL) }
        let pool = Pool(platform: platform, hosts: hosts.sorted(), proxy: preferences.proxyHost, port: preferences.proxyPort)
        let session = try session(for: preferences)

        var lastError: Error = URLError(.cannotLoadFromNetwork)
        let order = (health[pool] ?? RouteHealth()).ordered(hosts)
        for host in order {
            try Task.checkCancellation()
            guard let candidate = urls.first(where: { $0.host == host }) else { continue }
            do {
                let request = MediaRequest.make(url: candidate, platform: platform, preferences: preferences)
                let (data, response) = try await session.data(for: request)
                try Task.checkCancellation()
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw ImageHTTPError(status: status) }
                let value: Value
                do { value = try decode(data) }
                catch { lastError = error; continue }
                health[pool, default: RouteHealth()].succeeded(host)
                return value
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                guard MediaRequest.canRetry(error) else { throw error }
                if (error as? ImageHTTPError)?.status != 404 { health[pool, default: RouteHealth()].failed(host) }
                lastError = error
            }
        }
        throw lastError
    }
}
