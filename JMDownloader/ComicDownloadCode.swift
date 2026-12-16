import Foundation
import CryptoKit

enum ComicDownloadCode {
    static let maximumItems = 1000
    static let maximumLength = 2_000_000

    struct Share: Identifiable {
        let id: UUID
        let code: String
        let count: Int
    }

    private struct Entry: Codable {
        let platform: ComicPlatform
        let id: String
        let title: String
    }

    private struct Payload: Codable {
        let version: Int
        let nonce: UUID
        let comics: [Entry]
    }

    enum Failure: LocalizedError {
        case empty, missingSource, tooMany, invalid, unsupported

        var errorDescription: String? {
            switch self {
            case .empty: tr("请先选择漫画。")
            case .missingSource: tr("所选 PDF 包含没有有效来源编号的文件，请取消选择这些文件后重试。")
            case .tooMany: tr("一次最多分享 1000 部漫画。")
            case .invalid: tr("下载码无效或不完整，请重新复制完整下载码。")
            case .unsupported: tr("此下载码来自较新的版本，请更新软件后重试。")
            }
        }
    }

    static func share(files: [LocalPDF]) throws -> Share {
        let comics = files.compactMap(\.comic)
        guard comics.count == files.count else { throw Failure.missingSource }
        return try share(comics: comics)
    }

    static func share(comics: [Comic]) throws -> Share {
        guard !comics.isEmpty else { throw Failure.empty }
        var numbers = Set<UInt64>()
        var identifiers = Set<String>()
        for comic in comics {
            switch comic.source {
            case .jmcomic:
                guard let number = jmNumber(comic.id) else { throw Failure.missingSource }
                numbers.insert(number)
            case .picacg:
                guard let id = canonicalID(comic.id, platform: .picacg) else { throw Failure.missingSource }
                identifiers.insert(id)
            }
            guard numbers.count + identifiers.count <= maximumItems else { throw Failure.tooMany }
        }
        let code = try CompactDownloadCode.encode(numbers: numbers, identifiers: identifiers)
        guard code.utf8.count <= maximumLength else { throw Failure.tooMany }
        return Share(id: UUID(), code: code, count: numbers.count + identifiers.count)
    }

    static func decode(_ text: String) throws -> [Comic] {
        guard text.utf8.count <= maximumLength else { throw Failure.invalid }
        let code = text.filter { !$0.isWhitespace }
        if code.hasPrefix("JM2.") { return try CompactDownloadCode.decode(code) }
        let parts = code.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw Failure.invalid }
        guard parts[0] == "JMDL1" else {
            throw parts[0].hasPrefix("JMDL") ? Failure.unsupported : Failure.invalid
        }
        guard let data = decodeBase64(String(parts[1])), checksum(data) == parts[2],
              !data.contains(0), String(data: data, encoding: .utf8) != nil,
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { throw Failure.invalid }
        guard payload.version == 1 else { throw Failure.unsupported }
        guard !payload.comics.isEmpty, payload.comics.count <= maximumItems else { throw Failure.invalid }
        var seen = Set<String>()
        var comics: [Comic] = []
        for entry in payload.comics {
            guard let identifier = canonicalID(entry.id, platform: entry.platform),
                  entry.title.count <= 300 else { throw Failure.invalid }
            // Validate every entry, then keep the first title (including its fallback).
            guard seen.insert(entry.platform.rawValue + ":" + identifier).inserted else { continue }
            let title = entry.title.trimmingCharacters(in: titleWhitespace)
            comics.append(Comic(id: identifier, title: title.isEmpty ? entry.platform.label + " " + identifier : title, platform: entry.platform))
        }
        return comics
    }

    private static let titleWhitespace = CharacterSet.whitespacesAndNewlines
        .subtracting(CharacterSet(charactersIn: "\u{200B}"))

    private static func jmNumber(_ id: String) -> UInt64? {
        guard (1...20).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt64(id), number > 0 else { return nil }
        return number
    }

    static func canonicalID(_ id: String, platform: ComicPlatform) -> String? {
        switch platform {
        case .jmcomic: return jmNumber(id).map { String($0) }
        case .picacg:
            guard id.utf8.count == 24, id.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { return nil }
            return id.lowercased()
        }
    }

    // Only compare aliases during code import. Never rewrite persisted keys or filenames.
    static func importKey(_ key: String) -> String {
        guard let colon = key.firstIndex(of: ":"),
              let platform = ComicPlatform(rawValue: String(key[..<colon])),
              let id = canonicalID(String(key[key.index(after: colon)...]), platform: platform) else { return key }
        return platform.rawValue + ":" + id
    }

    static func decodeBase64(_ text: String) -> Data? {
        let bytes = text.utf8
        let length = bytes.prefix { $0 != 61 }.count
        let padding = (4 - length % 4) % 4
        guard padding != 3, bytes.count - length <= padding,
              bytes.dropFirst(length).allSatisfy({ $0 == 61 }) else { return nil }
        var encoded = Array(bytes.prefix(length))
        for i in encoded.indices {
            if encoded[i] == 45 { encoded[i] = 43 }
            if encoded[i] == 95 { encoded[i] = 47 }
        }
        // Like Okio, accept nonzero unused bits without relying on the OS decoder.
        if padding > 0 {
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
            guard let last = alphabet.firstIndex(of: encoded[length - 1]) else { return nil }
            encoded[length - 1] = alphabet[last & (padding == 2 ? 48 : 60)]
            encoded.append(contentsOf: repeatElement(61, count: padding))
        }
        return Data(base64Encoded: Data(encoded))
    }

    private static func checksum(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    struct ImportPlan {
        var queued: [String: [Comic]] = [:]
        var downloaded = 0
        var blocked = 0
        var running = 0
        var missingPlatforms = Set<ComicPlatform>()
    }

    // Complete all validation and account checks before any enqueue/resume.
    static func planImport(_ text: String, enabled: Bool, scanning: Bool,
                           downloadedKeys: Set<String>, jobs: [DownloadJob],
                           account: (ComicPlatform) -> String?, blacklist: (String) -> Set<String>,
                           known: (String) -> [Comic], blocked: (Comic) -> Bool,
                           selection: Set<String>? = nil, preview: Bool = false) throws -> ImportPlan {
        guard enabled else { throw JMError.message(tr("请先在开发者功能中开启下载码分享。")) }
        guard !scanning else { throw JMError.message(tr("正在读取下载目录，请稍后重试。")) }
        let comics = try decode(text)
        let downloaded = Set(downloadedKeys.map(importKey))
        var plan = ImportPlan()
        var missing = Set<ComicPlatform>()
        var restrictions = [String: Set<String>]()
        var metadata = [String: [String: Comic]]()
        var existing = [String: [String: DownloadJob]]()
        var active = Set<String>()
        for job in jobs {
            let key = importKey(DownloadCatalog.key(job.comic))
            if job.isInActiveBatch { active.insert(key) }
            else { existing[job.owner, default: [:]][key] = job }
        }
        for var comic in comics {
            let key = DownloadCatalog.key(comic)
            if let selection, !selection.contains(key) { continue }
            if downloaded.contains(key) { plan.downloaded += 1; continue }
            if active.contains(key) { plan.running += 1; continue }
            guard let owner = account(comic.source) else { missing.insert(comic.source); continue }
            if restrictions[owner] == nil {
                restrictions[owner] = Set(blacklist(owner).map(importKey))
                metadata[owner] = Dictionary(known(owner).map { (importKey(DownloadCatalog.key($0)), $0) },
                                             uniquingKeysWith: { _, last in last })
            }
            let job = existing[owner]?[key]
            let cached = metadata[owner]?[key] ?? job?.comic
            if restrictions[owner]?.contains(key) == true || blocked(comic) || cached.map(blocked) == true {
                plan.blocked += 1
                continue
            }
            if let job {
                // enqueue resumes by the original ID. Keep its UUID and partial data.
                comic.id = job.comic.id
            }
            plan.queued[owner, default: []].append(comic)
        }
        plan.missingPlatforms = missing
        guard preview || missing.isEmpty else {
            throw JMError.message(String(format: tr("请先登录 %@，再导入下载码。"), missing.map(\.label).sorted().joined(separator: tr("、"))))
        }
        return plan
    }
}

extension AppStore {
    func downloadCodePlan(_ text: String, selection: Set<String>? = nil, preview: Bool = false) throws -> ComicDownloadCode.ImportPlan {
        try ComicDownloadCode.planImport(
            text, enabled: preferences.downloadCodeEnabled == true, scanning: scanningDownloads,
            downloadedKeys: downloadedComicKeys, jobs: jobs, account: accountForComics(on:),
            blacklist: blacklistedComicKeys(owner:), known: { owner in
                (self.libraries[owner]?.cachedRecommendations ?? []) + (self.libraries[owner]?.favorites ?? [])
            }, blocked: isBlocked, selection: selection, preview: preview)
    }

    @discardableResult func importDownloadCode(_ text: String, selection: Set<String>? = nil) throws -> String {
        let plan = try downloadCodePlan(text, selection: selection)
        let queued = plan.queued
        let (downloaded, running, blocked) = (plan.downloaded, plan.running, plan.blocked)
        let count = queued.values.reduce(0) { $0 + $1.count }
        for owner in queued.keys.sorted() { enqueue(queued[owner] ?? [], forAccount: owner) }
        var messages = [count > 0 ? String(format: tr("已加入或恢复 %ld 个下载任务"), count) : tr("没有需要新增的下载任务")]
        if downloaded > 0 { messages.append(String(format: tr("%ld 部已下载"), downloaded)) }
        if running > 0 { messages.append(String(format: tr("%ld 部正在下载"), running)) }
        if blocked > 0 { messages.append(String(format: tr("%ld 部已被黑名单过滤"), blocked)) }
        return messages.joined(separator: tr("；"))
    }
}
