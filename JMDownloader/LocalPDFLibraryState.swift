import Foundation
import Combine

struct LocalPDF: Identifiable, Equatable, Sendable {
    let url: URL
    var title: String
    var author = ""
    var coverIndex = 0
    let comicID: String
    let platform: ComicPlatform?
    var tags: [String]
    let pages: Int
    let bytes: Int64
    let date: Date
    var id: String { url.lastPathComponent }
    var comicKey: String {
        guard let platform, !comicID.isEmpty else { return "file:" + id }
        return platform.rawValue + ":" + comicID
    }
    var reference: String { platform.map { "\($0.label) \(comicID)" } ?? tr("本地 PDF") }
}

struct LocalPDFExclusion: Codable, Identifiable, Equatable, Sendable {
    let filename: String
    let title: String
    let reference: String
    let tags: [String]
    // A small first-page thumbnail survives deletion of the source PDF.
    let cover: Data?
    var id: String { filename }
}

struct PDFCategory: Identifiable, Sendable {
    let id: String
    let title: String
    let files: [LocalPDF]
}

struct PDFShelfArrangement: Codable, Equatable, Sendable {
    var categorizes = false
    var collections: [String: Set<String>]?
    var privateKeys: Set<String>?
    var metadata: [String: ShelfMetadata]?
    func isPrivate(_ file: LocalPDF) -> Bool { privateKeys?.contains(file.comicKey) == true }
    var pinned = Set<String>()
    var favorites = Set<String>()

    func isMarked(_ file: LocalPDF) -> Bool { favorites.contains(file.comicKey) || pinned.contains(file.id) }
    func markedKeys(in files: [LocalPDF]) -> Set<String> {
        favorites.union(files.filter { pinned.contains($0.id) }.map(\.comicKey))
    }
    mutating func setMarked(_ marked: Bool, file: LocalPDF, files: [LocalPDF]) {
        pinned.subtract(files.filter { $0.comicKey == file.comicKey }.map(\.id))
        pinned.remove(file.id)
        if marked { favorites.insert(file.comicKey) } else { favorites.remove(file.comicKey) }
    }

    func categories(for files: [LocalPDF]) -> [PDFCategory] {
        let favorites = markedKeys(in: files)
        var seen = Set<String>()
        let unique = files.filter { seen.insert($0.comicKey).inserted }
        let favoriteFiles = unique.filter { favorites.contains($0.comicKey) }
        var groups = [PDFCategory(id: "favorites", title: "置顶", files: favoriteFiles)]
        var candidates: [String: [LocalPDF]] = [:]
        var names: [String: String] = [:]
        for file in unique where !favorites.contains(file.comicKey) {
            var fileTags = Set<String>()
            for tag in file.tags.sorted() {
                let key = ComicSearchQuery.normalizedTag(tag)
                guard Self.isCategoryTag(key), fileTags.insert(key).inserted else { continue }
                candidates[key, default: []].append(file)
                if names[key] == nil { names[key] = tag.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }
        // Claim the biggest shared tags first. Each comic can be claimed only once.
        let ordered = candidates.keys.sorted { left, right in
            let a = candidates[left]?.count ?? 0
            let b = candidates[right]?.count ?? 0
            return a == b ? left < right : a > b
        }
        var assigned = favorites
        for key in ordered {
            let files = (candidates[key] ?? []).filter { assigned.insert($0.comicKey).inserted }
            if !files.isEmpty { groups.append(PDFCategory(id: "tag:" + key, title: names[key] ?? key, files: files)) }
        }
        let others = unique.filter { !assigned.contains($0.comicKey) }
        if !others.isEmpty { groups.append(PDFCategory(id: "other", title: "未分类", files: others)) }
        return groups
    }

    static func isCategoryTag(_ key: String) -> Bool {
        guard key.contains(where: { $0.isLetter }) else { return false }
        let generic: Set<String> = ["汉化", "中文", "中国翻译", "日文", "英文", "完结", "连载", "无标签", "无", "其他", "未分类", "收藏"]
        guard !generic.contains(key) else { return false }
        return key.range(of: #"^(?:c|comiket|comic market)\s*[0-9]+[a-z]?$"#, options: .regularExpression) == nil
    }
}

struct PDFCategoryIndex: Codable, Sendable {
    struct Input: Equatable, Codable, Sendable {
        let tagsByComic: [String: [String]]
        let favorites: Set<String>
    }

    private struct Group: Codable, Sendable {
        let id: String
        let title: String
    }

    let input: Input
    private let groups: [Group]
    private let membership: [String: String]

    init(input: Input, categories: [PDFCategory]) {
        self.input = input
        groups = categories.map { Group(id: $0.id, title: $0.title) }
        membership = Dictionary(uniqueKeysWithValues: categories.flatMap { group in
            group.files.map { ($0.comicKey, group.id) }
        })
    }

    func categories(for files: [LocalPDF]) -> [PDFCategory] {
        var seen = Set<String>()
        var byGroup: [String: [LocalPDF]] = [:]
        for file in files where seen.insert(file.comicKey).inserted {
            byGroup[membership[file.comicKey] ?? "other", default: []].append(file)
        }
        var result = groups.compactMap { group -> PDFCategory? in
            let members = byGroup.removeValue(forKey: group.id) ?? []
            guard group.id == "favorites" || !members.isEmpty else { return nil }
            return PDFCategory(id: group.id, title: group.id == "favorites" ? "置顶" : group.title, files: members)
        }
        if let others = byGroup["other"], !others.isEmpty {
            result.append(PDFCategory(id: "other", title: "未分类", files: others))
        }
        return result
    }
}

@MainActor
final class LocalPDFLibraryState: ObservableObject {
    @Published private(set) var exclusions: [LocalPDFExclusion] = []
    @Published private(set) var arrangement = PDFShelfArrangement()
    @Published private(set) var categoryIndex: PDFCategoryIndex?
    @Published private(set) var files: [LocalPDF] = []
    @Published private(set) var hasScannedFiles = false
    @Published var expandedCategories = Set<String>()
    @Published var topRequest = 0
    @Published var resumeRequested = false
    var scrollOffset: CGFloat = 0
    private var categoryInteractionAfter = Date.distantPast

    @discardableResult func toggleCategory(_ id: String, now: Date = .now) -> Bool {
        guard now >= categoryInteractionAfter else { return false }
        categoryInteractionAfter = now.addingTimeInterval(0.45)
        if expandedCategories.contains(id) { expandedCategories.remove(id) }
        else { expandedCategories.insert(id) }
        return true
    }
    let documents: URL
    let reading: PDFReadingStore
    private let persistenceURL: URL?
    private var hiddenAtLaunch = Set<String>()
    private var loadFailed = false
    private var arrangementLoadFailed = false

    init(documents: URL = DiskStore.documents, persistenceURL: URL? = nil, legacyDefaults: UserDefaults? = nil) {
        self.documents = documents.standardizedFileURL
        self.persistenceURL = persistenceURL
        reading = PDFReadingStore(
            url: persistenceURL?.deletingPathExtension().appendingPathExtension("reading.json"),
            defaults: legacyDefaults
        )
        if let url = categoryIndexURL, let data = try? Data(contentsOf: url) {
            categoryIndex = try? JSONDecoder().decode(PDFCategoryIndex.self, from: data)
        }
        if let url = arrangementURL, FileManager.default.fileExists(atPath: url.path) {
            do { arrangement = try JSONDecoder().decode(PDFShelfArrangement.self, from: Data(contentsOf: url)) }
            catch { arrangementLoadFailed = true }
        }
        guard let persistenceURL, FileManager.default.fileExists(atPath: persistenceURL.path) else { return }
        do {
            let records = try JSONDecoder().decode([LocalPDFExclusion].self, from: Data(contentsOf: persistenceURL))
            guard records.allSatisfy({ Self.validFilename($0.filename) }), Set(records.map(\.id)).count == records.count else {
                throw JMError.message(tr("PDF 不喜欢记录无效。"))
            }
            exclusions = records
            hiddenAtLaunch = Set(records.map(\.id))
        } catch { loadFailed = true }
    }

    private var arrangementURL: URL? {
        persistenceURL.map { $0.deletingPathExtension().appendingPathExtension("arrangement.json") }
    }

    private var categoryIndexURL: URL? {
        persistenceURL.map { $0.deletingPathExtension().appendingPathExtension("categories.json") }
    }

    func updateFiles(_ files: [LocalPDF]) {
        let migrated = arrangement.markedKeys(in: files)
        let resolved = Set(files.map(\.id)).intersection(arrangement.pinned)
        if !resolved.isEmpty {
            try? updateArrangement { $0.favorites = migrated; $0.pinned.subtract(resolved) }
        }
        if self.files != files { self.files = files }
        if !hasScannedFiles { hasScannedFiles = true }
    }

    func prepareCategories(for files: [LocalPDF]) async {
        let favorites = arrangement.markedKeys(in: files)
        let task = Task.detached(priority: .utility) {
            var tags = [String: Set<String>]()
            for file in files { tags[file.comicKey, default: []].formUnion(file.tags) }
            let input = PDFCategoryIndex.Input(tagsByComic: tags.mapValues { $0.sorted() }, favorites: favorites)
            return input
        }
        let input = await task.value
        guard !Task.isCancelled, categoryIndex?.input != input else { return }
        let rebuild = Task.detached(priority: .utility) {
            // A duplicate PDF may contain extra metadata. Use their combined tags for classification.
            var seen = Set<String>()
            let source = files.filter { seen.insert($0.comicKey).inserted }.map { file in
                var representative = file
                representative.tags = input.tagsByComic[file.comicKey] ?? []
                return representative
            }
            let arrangement = PDFShelfArrangement(favorites: favorites)
            return PDFCategoryIndex(input: input, categories: arrangement.categories(for: source))
        }
        let index = await rebuild.value
        guard !Task.isCancelled, arrangement.markedKeys(in: files) == favorites else { return }
        categoryIndex = index
        if let url = categoryIndexURL, let data = try? JSONEncoder().encode(index) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    func updateArrangement(_ update: (inout PDFShelfArrangement) -> Void) throws {
        guard !arrangementLoadFailed else { throw JMError.message(tr("PDF 分类设置无法读取，暂未覆盖原记录。")) }
        var next = arrangement
        update(&next)
        if let url = arrangementURL {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
        }
        arrangement = next
    }

    func isDisliked(_ filename: String) -> Bool { exclusions.contains { $0.id == filename } }
    func isVisible(_ filename: String) -> Bool { !hiddenAtLaunch.contains(filename) || !isDisliked(filename) }

    func dislike(_ file: LocalPDF, cover: Data?) throws {
        _ = try sourceURL(file.url)
        guard !isDisliked(file.id) else { return }
        let record = LocalPDFExclusion(filename: file.id, title: file.title, reference: file.reference, tags: file.tags, cover: cover)
        try save(exclusions + [record])
    }

    func block(_ file: LocalPDF, cover: Data?) throws {
        try dislike(file, cover: cover)
        hiddenAtLaunch.insert(file.id)
        objectWillChange.send()
    }

    func restore(_ filename: String) throws {
        try save(exclusions.filter { $0.id != filename })
        // A restored file can be disliked again without disappearing mid-session.
        hiddenAtLaunch.remove(filename)
    }

    var trashURL: URL {
        (persistenceURL?.deletingLastPathComponent() ?? documents).appendingPathComponent(".PDFTrash", isDirectory: true)
    }

    func trashSource(_ file: LocalPDF) throws {
        let url = try sourceURL(file.url)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? -1) == file.bytes, values.contentModificationDate == file.date else {
            throw JMError.message(tr("源 PDF 已不存在，请刷新后重试。"))
        }
        try PDFTrash.put(url, root: trashURL)
    }

    func deleteSource(_ file: LocalPDF) throws {
        let url = try sourceURL(file.url)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw JMError.message(tr("只能删除软件根目录中的源 PDF 文件。"))
        }
        // Never enumerate, delete a folder, or touch a task/cache/output sibling.
        try FileManager.default.removeItem(at: url)
    }

    func dislikeAndDelete(_ file: LocalPDF, cover: Data?) throws {
        // Saving must succeed before the source is removed. A failed deletion
        // leaves the dislike intact and can be retried without losing its cover.
        try dislike(file, cover: cover)
        try deleteSource(file)
    }

    private func save(_ records: [LocalPDFExclusion]) throws {
        guard !loadFailed else { throw JMError.message(tr("PDF 不喜欢记录无法读取，原始记录已保留，暂未覆盖。")) }
        if let persistenceURL {
            try FileManager.default.createDirectory(at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: persistenceURL, options: .atomic)
        }
        exclusions = records
    }

    private func sourceURL(_ url: URL) throws -> URL {
        let normalized = url.standardizedFileURL
        guard url.isFileURL, Self.validFilename(url.lastPathComponent),
              normalized.deletingLastPathComponent() == documents,
              normalized.resolvingSymlinksInPath().deletingLastPathComponent() == documents.resolvingSymlinksInPath() else {
            throw JMError.message(tr("只能操作软件根目录中的源 PDF 文件。"))
        }
        return normalized
    }

    private static func validFilename(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\")
            && (name as NSString).pathExtension.lowercased() == "pdf"
    }
}
