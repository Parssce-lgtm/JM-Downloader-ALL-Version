import Foundation
import Combine

struct PDFReadingItem: Identifiable {
    let file: LocalPDF
    let page: Int
    let date: Date

    var id: String { file.id }
    // Page indexes are zero-based. Apply thresholds when presenting, including
    // legacy and imported visits, without rewriting the exact resume position.
    var finished: Bool { page == file.pages - 1 || (page >= 2 && file.pages - (page + 1) <= 5) }
    var canContinue: Bool { page >= 2 && !finished }
    var progress: Double { Double(page + 1) / Double(file.pages) }

    enum Period: CaseIterable, Hashable {
        case today, yesterday, earlier

        var title: String {
            switch self {
            case .today: tr("今天")
            case .yesterday: tr("昨天")
            case .earlier: tr("更早")
            }
        }
    }

    func period(now: Date, calendar: Calendar = .current) -> Period {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return .yesterday }
        return .earlier
    }
}

struct PDFBookmark: Identifiable, Equatable {
    let page: Int
    let note: String
    var id: Int { page }
}

// Use the same document-relative filename as LocalPDF and the original page memory.
// Never persist absolute sandbox paths, covers, account details or comic metadata.
@MainActor
final class PDFReadingStore: ObservableObject {
    struct Visit: Codable, Sendable {
        let page: Int
        let date: Date
    }

    struct Record: Codable, Sendable {
        var visit: Visit?
        var monthlySeconds: [String: Int]?
        var bookmarks: [Int: String] = [:]
    }

    @Published private var records: [String: Record] = [:]
    private let url: URL?
    private let defaults: UserDefaults?
    private var unreadable = false

    init(url: URL?, defaults: UserDefaults? = nil) {
        self.url = url
        self.defaults = defaults
        guard let url else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            // Before 1.9 there was no read timestamp. Keep those entries in “Earlier”.
            let prefix = "pdfPage:"
            if let defaults {
                for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
                    let id = String(key.dropFirst(prefix.count))
                    guard id.lowercased().hasSuffix(".pdf"), let page = value as? Int, page >= 2 else { continue }
                    records[id] = Record(visit: Visit(page: page, date: .distantPast))
                }
            }
            return
        }
        do {
            records = try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: url))
        } catch {
            unreadable = true
        }
    }

    var hasHistory: Bool { records.values.contains { ($0.visit?.page ?? -1) >= 2 } }

    func history(in files: [LocalPDF]) -> [PDFReadingItem] {
        files.compactMap { file -> PDFReadingItem? in
            guard file.pages > 0, let visit = records[file.id]?.visit, visit.page >= 2 else { return nil }
            return PDFReadingItem(file: file, page: min(max(0, visit.page), file.pages - 1), date: visit.date)
        }.sorted { a, b in
            a.date == b.date ? a.id < b.id : a.date > b.date
        }
    }

    func initialPage(for id: String, count: Int, requested: Int?, remember: Bool) -> Int {
        guard count > 0 else { return 0 }
        let saved = records[id]?.visit?.page ?? 0
        return min(max(0, requested ?? (remember ? saved : 0)), count - 1)
    }

    static func month(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    func record(_ id: String, page: Int, count: Int, date: Date = .now, seconds: TimeInterval = 0) throws {
        guard page >= 2, page < count else { return }
        try update { next in
            var entry = next[id] ?? Record()
            entry.visit = Visit(page: page, date: date)
            if seconds >= 1 && seconds.isFinite {
                var times = entry.monthlySeconds ?? [:]
                let month = Self.month(date)
                times[month] = max(0, min(times[month] ?? 0, 31 * 86400)) + Int(min(seconds, 86400))
                entry.monthlySeconds = times
            }
            next[id] = entry
        }
    }

    func seconds(_ id: String, month: String?) -> Int {
        let times = records[id]?.monthlySeconds ?? [:]
        return times.filter { month == nil || $0.key == month }.values.reduce(0) { $0 + min(31 * 86400, max(0, $1)) }
    }

    func removeHistory(_ ids: Set<String>) throws {
        try update { next in
            for id in ids {
                next[id]?.visit = nil
                next[id]?.monthlySeconds = nil
                if next[id]?.bookmarks.isEmpty == true { next[id] = nil }
            }
        }
        for id in ids { defaults?.removeObject(forKey: "pdfPage:" + id) }
    }

    func clearHistory() throws {
        try removeHistory(Set(records.keys))
    }

    func bookmarks(for id: String, count: Int) -> [PDFBookmark] {
        guard let notes = records[id]?.bookmarks else { return [] }
        return notes.compactMap { page, note -> PDFBookmark? in
            guard page >= 0, page < count else { return nil }
            return PDFBookmark(page: page, note: note)
        }.sorted { $0.page < $1.page }
    }

    // An empty note is a valid bookmark. Only nil removes it.
    func setBookmark(_ id: String, page: Int, count: Int, note: String?) throws {
        guard page >= 0, page < count else { return }
        try update { next in
            next[id, default: Record()].bookmarks[page] = note?.trimmingCharacters(in: .whitespacesAndNewlines)
            if next[id]?.visit == nil && next[id]?.bookmarks.isEmpty == true { next[id] = nil }
        }
    }

    func exportRecords() throws -> [String: Record] {
        guard !unreadable else { throw JMError.message(tr("阅读记录无法读取，已保留原文件。")) }
        return records
    }

    func merge(_ incoming: [String: Record], files: [LocalPDF]) throws {
        let filenames = Dictionary(files.map { ($0.comicKey, $0.id) }, uniquingKeysWith: { first, _ in first })
        let exact = Set(files.map(\.id))
        try update { local in
            for (name, record) in incoming {
                let alias = DownloadCatalog.key(filename: name).flatMap { filenames[$0] }
                let id = exact.contains(name) ? name : alias ?? name
                var entry = local[id] ?? Record()
                if let visit = record.visit, entry.visit == nil || visit.date > (entry.visit?.date ?? .distantPast) {
                    entry.visit = visit
                }
                if let incomingTimes = record.monthlySeconds {
                    entry.monthlySeconds = (entry.monthlySeconds ?? [:]).merging(incomingTimes, uniquingKeysWith: max)
                }
                entry.bookmarks.merge(record.bookmarks) { current, _ in current }
                local[id] = entry
            }
        }
    }

    private func update(_ edit: (inout [String: Record]) -> Void) throws {
        guard !unreadable else { throw JMError.message(tr("阅读记录无法读取，已保留原文件。")) }
        var next = records
        edit(&next)
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
        }
        records = next
    }
}
