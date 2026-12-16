import SwiftUI
import CryptoKit

struct ShelfFeatures: Equatable {
    let filters: Bool
    let collections: Bool

    init(_ preferences: Preferences) {
        filters = preferences.advancedFilterEnabled == true
        collections = preferences.pdfCollectionsEnabled == true
    }

    func permitted(_ filter: ShelfFilter) -> ShelfFilter {
        var result = filters ? filter : ShelfFilter()
        result.collection = collections ? filter.collection : nil
        return result
    }
}

struct ShelfFilter: Equatable {
    enum Reading: String, CaseIterable { case any = "全部", new = "未读", reading = "阅读中", finished = "已读完" }
    var collection: String?
    var reading = Reading.any
    var author = ""
    var included = ""
    var excluded = ""
    var language = ""
    var minPages = ""
    var maxPages = ""
    var minMB = ""
    var maxMB = ""
    var active: Bool { self != ShelfFilter() }

    func accepts(_ file: LocalPDF, collections: [String: Set<String>], progress: PDFReadingItem?) -> Bool {
        guard active else { return true }
        if let collection, collections[collection]?.contains(file.comicKey) != true { return false }
        if reading != .any {
            let status: Reading = progress.map { $0.finished ? .finished : .reading } ?? .new
            if reading != status { return false }
        }
        let size = Double(file.bytes) / 1_000_000
        guard file.pages >= (Int(minPages) ?? 0), file.pages <= (Int(maxPages) ?? Int.max),
              size >= (Double(minMB) ?? 0), size <= (Double(maxMB) ?? .greatestFiniteMagnitude) else { return false }
        let text = file.tags + [file.title, file.author]
        for word in [author, language] where !word.isEmpty {
            if !text.contains(where: { $0.localizedCaseInsensitiveContains(word) }) { return false }
        }
        func tokens(_ s: String) -> Set<String> {
            Set(s.split { ",，、\n".contains($0) }.map { ComicSearchQuery.normalizedTag(String($0)) }.filter { !$0.isEmpty })
        }
        let tags = Set(file.tags.map(ComicSearchQuery.normalizedTag))
        return tokens(included).isSubset(of: tags) && tags.isDisjoint(with: tokens(excluded))
    }
}

struct ShelfFilterView: View {
    @Binding var filter: ShelfFilter
    let names: [String]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if !names.isEmpty {
                    Picker(tr("漫画合集"), selection: $filter.collection) {
                        Text(tr("全部")).tag(nil as String?)
                        ForEach(names, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
                Picker(tr("阅读状态"), selection: $filter.reading) {
                    ForEach(ShelfFilter.Reading.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }
                Section(tr("标题或标签")) {
                    TextField(tr("作者"), text: $filter.author)
                    TextField(tr("语言"), text: $filter.language)
                }
                Section(tr("多个标签用逗号分隔")) {
                    TextField(tr("同时包含"), text: $filter.included)
                    TextField(tr("排除标签"), text: $filter.excluded)
                }
                limits(tr("页数"), $filter.minPages, $filter.maxPages)
                limits("MB", $filter.minMB, $filter.maxMB)
                Button(tr("重置")) { filter = ShelfFilter() }
            }
            .navigationTitle(tr("高级筛选")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
        }
    }
    private func limits(_ title: String, _ lower: Binding<String>, _ upper: Binding<String>) -> some View {
        Section(title) {
            HStack {
                TextField(tr("最小值"), text: lower)
                Text("–")
                TextField(tr("最大值"), text: upper)
            }.keyboardType(.numberPad)
        }
    }
}

struct ShelfCollectionsView: View {
    @ObservedObject var library: LocalPDFLibraryState
    let selected: Set<String>
    @Binding var filter: ShelfFilter
    @State private var name = ""
    @State private var failure: String?
    @State private var removing: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let groups = library.arrangement.collections ?? [:]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            List {
                HStack {
                    TextField(tr("新建合集"), text: $name)
                    Button(tr("添加")) {
                        save(trimmed, members: selected)
                        name = ""
                    }.disabled(trimmed.isEmpty || groups[trimmed] != nil)
                }
                Section(selected.isEmpty ? tr("查看合集") : tr("点击加入或移出合集")) {
                    ForEach(groups.keys.sorted(), id: \.self) { key in
                        let members = groups[key] ?? []
                        let included = selected.isSubset(of: members)
                        Button {
                            if selected.isEmpty { filter = ShelfFilter(collection: key); dismiss() }
                            else { save(key, members: included ? members.subtracting(selected) : members.union(selected)) }
                        } label: {
                            HStack {
                                Text(key)
                                Spacer()
                                Text(members.count.formatted()).foregroundStyle(.secondary)
                                if !selected.isEmpty { Image(systemName: included ? "checkmark.circle.fill" : "circle") }
                            }
                        }
                        .swipeActions {
                            Button(tr("删除"), role: .destructive) { removing = key }
                        }
                    }
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .navigationTitle(tr("漫画合集")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
            .alert(tr("移除合集？PDF 文件会保留。"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { key in
                Button(tr("取消"), role: .cancel) {}
                Button(tr("删除"), role: .destructive) { save(key, members: nil) }
            }
        }
    }
    private func save(_ name: String, members: Set<String>?) {
        do {
            try library.updateArrangement {
                var groups = $0.collections ?? [:]
                groups[name] = members
                $0.collections = groups
            }
            if members == nil && filter.collection == name { filter.collection = nil }
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

struct TrashedPDF: Identifiable, Sendable {
    let url: URL
    let deleted: Date
    var id: URL { url }
    var expiration: Date { deleted.addingTimeInterval(30 * 86400) }
}

enum PDFTrash {
    // A private folder per removal preserves duplicate names and original modification dates.
    static func put(_ source: URL, root: URL, now: Date = .now) throws {
        let folder = root.appendingPathComponent("\(Int(now.timeIntervalSince1970))_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try FileManager.default.moveItem(at: source, to: folder.appendingPathComponent(source.lastPathComponent)) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
    }

    static func entries(in root: URL, now: Date = .now) throws -> [TrashedPDF] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        var rows: [TrashedPDF] = []
        for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let parts = folder.lastPathComponent.split(separator: "_")
            guard parts.count == 2, let stamp = Int(parts[0]), UUID(uuidString: String(parts[1])) != nil,
                  folder.resourceIsRegularDirectory, let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
                  children.count == 1, let pdf = children.first, pdf.pathExtension.lowercased() == "pdf",
                  let values = try? pdf.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let row = TrashedPDF(url: pdf, deleted: Date(timeIntervalSince1970: TimeInterval(stamp)))
            if row.expiration <= now { try fm.removeItem(at: pdf); try? fm.removeItem(at: folder) }
            else { rows.append(row) }
        }
        return rows.sorted { $0.deleted > $1.deleted }
    }

    static func restore(_ row: TrashedPDF, to documents: URL) throws {
        // moveItem fails on conflicts. Never replace a newer download.
        try FileManager.default.moveItem(at: row.url, to: documents.appendingPathComponent(row.url.lastPathComponent))
        try? FileManager.default.removeItem(at: row.url.deletingLastPathComponent())
    }

    static func duplicates(_ files: [LocalPDF]) async throws -> [[LocalPDF]] {
        try await Task.detached(priority: .utility) {
            var matches = [Data: [LocalPDF]]()
            for group in Dictionary(grouping: files, by: \.bytes).values where group.count > 1 {
                for file in group {
                    let handle = try FileHandle(forReadingFrom: file.url)
                    defer { try? handle.close() }
                    var digest = SHA256()
                    while let block = try handle.read(upToCount: 262144), !block.isEmpty {
                        try Task.checkCancellation()
                        digest.update(data: block)
                    }
                    matches[Data(digest.finalize()), default: []].append(file)
                }
            }
            return matches.values.filter { $0.count > 1 }.sorted { $0[0].bytes > $1[0].bytes }
        }.value
    }
}

private extension URL {
    var resourceIsRegularDirectory: Bool {
        guard let v = try? resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return v.isDirectory == true && v.isSymbolicLink != true
    }
}

extension AppStore {
    func moveToTrash(_ file: LocalPDF) throws {
        let matches = jobs.filter { $0.output?.standardizedFileURL == file.url.standardizedFileURL }
        guard !matches.contains(where: \.isInActiveBatch) else { throw JMError.message(tr("操作未完成")) }
        try pdfLibrary.trashSource(file)
        // A moved output must no longer suppress a later download of the same book.
        for job in matches {
            change(job.id) {
                $0.output = nil
                $0.state = .deleted
                $0.message = tr("移入回收站")
                $0.repairing = nil
            }
        }
        if !matches.isEmpty { persist() }
    }
}

struct ShelfCleanupView: View {
    let library: LocalPDFLibraryState
    let files: [LocalPDF]
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var trash: [TrashedPDF] = []
    @State private var duplicates: [[LocalPDF]] = []
    @State private var scanning = false
    @State private var scanned = false
    @State private var removed = Set<String>()
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            List {
                Section(tr("回收站 · 保留 30 天")) {
                    if trash.isEmpty { Text(tr("回收站为空")).foregroundStyle(.secondary) }
                    ForEach(trash) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.url.lastPathComponent).lineLimit(2)
                            HStack {
                                Text(row.expiration, style: .date).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button(tr("恢复")) {
                                    do {
                                        try PDFTrash.restore(row, to: library.documents)
                                        removed.remove(row.url.lastPathComponent)
                                        store.scanDownloadDirectory()
                                        refresh()
                                    } catch { failure = error.localizedDescription }
                                }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
                Section {
                    Button(tr("检查重复文件")) {
                        scanning = true
                        Task {
                            defer { scanning = false }
                            do {
                                duplicates = try await PDFTrash.duplicates(files.filter { !removed.contains($0.id) })
                                scanned = true
                            } catch { failure = error.localizedDescription }
                        }
                    }.disabled(scanning)
                    if scanning { ProgressView() }
                    if scanned && duplicates.isEmpty { Text(tr("没有重复文件")) }
                }
                ForEach(duplicates, id: \.first?.id) { group in
                    Section(tr("内容完全相同")) {
                        ForEach(group) { file in
                            Text(file.id).swipeActions {
                                Button(tr("移入回收站"), role: .destructive) {
                                    do {
                                        try store.moveToTrash(file)
                                        removed.insert(file.id)
                                        duplicates = duplicates.map { $0.filter { $0.id != file.id } }.filter { $0.count > 1 }
                                        store.scanDownloadDirectory()
                                        refresh()
                                    } catch { failure = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .navigationTitle(tr("回收站与清理")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
            .onAppear { refresh() }
        }
    }
    private func refresh() {
        do { trash = try PDFTrash.entries(in: library.trashURL); failure = nil }
        catch { failure = error.localizedDescription }
    }
}
