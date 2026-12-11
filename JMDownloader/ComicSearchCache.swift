import Foundation
import CryptoKit

actor ComicSearchCache {
    static let shared = ComicSearchCache()
    struct Record: Codable, Sendable {
        var version = 2
        let label: String
        let comics: [Comic]
        let page: Int
        let hasMore: Bool
        let emptyBatches: Int
    }
    struct Entry: Identifiable, Sendable {
        let id: String
        let label: String
        let bytes: Int64
    }
    let directory: URL
    private(set) var revision = 0
    private var memory: [String: Record] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ComicSearchCache", isDirectory: true)
    }

    static func key(owner: String, query: ComicSearchQuery) -> String {
        let terms: [String]
        switch query {
        case .text(let text): terms = ["text", ComicSearchQuery.normalizedTag(text)]
        case .tag(let tag): terms = ["tag", ComicSearchQuery.normalizedTag(tag)]
        case .tags(let tags): terms = ["tags"] + Array(Set(tags.map(ComicSearchQuery.normalizedTag))).sorted()
        }
        let data = (try? JSONEncoder().encode([owner] + terms)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func load(owner: String, query: ComicSearchQuery) -> Record? {
        let key = Self.key(owner: owner, query: query)
        if let record = memory[key] { return record }
        guard let data = try? Data(contentsOf: url(key)), let record = try? JSONDecoder().decode(Record.self, from: data),
              record.page > 0 else { return nil }
        if case .text = query, record.version != 2 { return nil }
        guard (1...2).contains(record.version) else { return nil }
        if memory.count >= 8 { memory.removeAll() }
        memory[key] = record
        return record
    }

    func save(owner: String, query: ComicSearchQuery, record: Record, expectedRevision: Int) throws {
        guard expectedRevision == revision else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = Self.key(owner: owner, query: query)
        try JSONEncoder().encode(record).write(to: url(key), options: .atomic)
        if memory.count >= 8 { memory.removeAll() }
        memory[key] = record
    }

    func entries() -> [Entry] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.compactMap { file -> Entry? in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
            return Entry(id: file.deletingPathExtension().lastPathComponent, label: record.label, bytes: Int64(data.count))
        }.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.label == $1.label ? $0.id < $1.id : $0.label < $1.label
        }
    }

    func remove(_ id: String) throws {
        guard id.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return }
        revision += 1
        if FileManager.default.fileExists(atPath: url(id).path) { try FileManager.default.removeItem(at: url(id)) }
        memory[id] = nil
    }

    private func url(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }
}
