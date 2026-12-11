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
        var seen = Set<String>()
        var entries: [Entry] = []
        for comic in comics {
            guard validID(comic.id, platform: comic.source) else { throw Failure.missingSource }
            let identifier = comic.source == .picacg ? comic.id.lowercased() : comic.id
            if seen.insert(comic.source.rawValue + ":" + identifier).inserted {
                entries.append(Entry(platform: comic.source, id: identifier, title: String(comic.title.prefix(300))))
            }
            guard entries.count <= maximumItems else { throw Failure.tooMany }
        }
        let nonce = UUID()
        let code = try CompactDownloadCode.encode(comics)
        guard code.utf8.count <= maximumLength else { throw Failure.tooMany }
        return Share(id: nonce, code: code, count: entries.count)
    }

    static func decode(_ text: String) throws -> [Comic] {
        guard text.utf8.count <= maximumLength else { throw Failure.invalid }
        let code = text.filter { !$0.isWhitespace }
        if code.hasPrefix("JM2.") { return try CompactDownloadCode.decode(code) }
        let parts = code.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw Failure.invalid }
        guard parts[0] == "JMDL1" else {
            throw parts[0].hasPrefix("JMDL") ? Failure.unsupported : Failure.invalid
        }
        var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded), checksum(data) == parts[2],
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { throw Failure.invalid }
        guard payload.version == 1 else { throw Failure.unsupported }
        guard !payload.comics.isEmpty, payload.comics.count <= maximumItems else { throw Failure.invalid }
        var seen = Set<String>()
        var comics: [Comic] = []
        for entry in payload.comics {
            guard validID(entry.id, platform: entry.platform), entry.title.count <= 300 else { throw Failure.invalid }
            let identifier = entry.platform == .picacg ? entry.id.lowercased() : entry.id
            guard seen.insert(entry.platform.rawValue + ":" + identifier).inserted else { continue }
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            comics.append(Comic(id: identifier, title: title.isEmpty ? entry.platform.label + " " + identifier : title, platform: entry.platform))
        }
        return comics
    }

    private static func validID(_ identifier: String, platform: ComicPlatform) -> Bool {
        let bytes = Array(identifier.utf8)
        switch platform {
        case .jmcomic:
            return (1...20).contains(bytes.count) && bytes.allSatisfy { (48...57).contains($0) } && bytes.contains { $0 != 48 }
        case .picacg:
            return bytes.count == 24 && bytes.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
        }
    }

    private static func checksum(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension AppStore {
    @discardableResult func importDownloadCode(_ text: String) throws -> String {
        guard preferences.downloadCodeEnabled == true else { throw JMError.message(tr("请先在开发者功能中开启下载码分享。")) }
        guard !scanningDownloads else { throw JMError.message(tr("正在读取下载目录，请稍后重试。")) }
        let comics = try ComicDownloadCode.decode(text)
        var queued: [String: [Comic]] = [:]
        var downloaded = 0
        var blocked = 0
        var running = 0
        var missing = Set<ComicPlatform>()
        for comic in comics {
            if isDownloaded(comic) { downloaded += 1; continue }
            guard let owner = accountForComics(on: comic.source) else { missing.insert(comic.source); continue }
            if isAutomaticExcluded(comic, owner: owner) || isBlocked(comic) { blocked += 1; continue }
            if jobs.contains(where: { $0.owner == owner && $0.comic.source == comic.source && $0.comic.id == comic.id && $0.state.isRunning }) {
                running += 1; continue
            }
            queued[owner, default: []].append(comic)
        }
        guard missing.isEmpty else {
            throw JMError.message(String(format: tr("请先登录 %@，再导入下载码。"), missing.map(\.label).sorted().joined(separator: tr("、"))))
        }
        let count = queued.values.reduce(0) { $0 + $1.count }
        for owner in queued.keys.sorted() { enqueue(queued[owner] ?? [], forAccount: owner) }
        var messages = [count > 0 ? String(format: tr("已加入或恢复 %ld 个下载任务"), count) : tr("没有需要新增的下载任务")]
        if downloaded > 0 { messages.append(String(format: tr("%ld 部已下载"), downloaded)) }
        if running > 0 { messages.append(String(format: tr("%ld 部正在下载"), running)) }
        if blocked > 0 { messages.append(String(format: tr("%ld 部已被黑名单过滤"), blocked)) }
        return messages.joined(separator: tr("；"))
    }
}
