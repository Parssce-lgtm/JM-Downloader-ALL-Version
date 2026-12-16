import SwiftUI

struct ShelfMetadata: Codable, Equatable, Sendable {
    var title: String?
    var author: String?
    var tags: [String]?
    var cover: Int?

    func applying(to original: LocalPDF) -> LocalPDF {
        var file = original
        if let title, !title.isEmpty { file.title = title }
        if let author { file.author = author }
        if let tags { file.tags = tags }
        if let cover, (0..<file.pages).contains(cover) { file.coverIndex = cover }
        return file
    }
}

struct MetadataEditor: View {
    let file: LocalPDF
    let library: LocalPDFLibraryState
    @State private var title = ""
    @State private var author = ""
    @State private var tags = ""
    @State private var cover = 0
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(tr("封面")) {
                    PDFPageImage(url: file.url, index: cover, width: 420)
                        .id(cover).frame(maxWidth: .infinity).frame(height: 180)
                    Stepper(String(format: tr("第 %ld 页"), cover + 1), value: $cover, in: 0...max(0, file.pages - 1))
                }
                Section {
                    TextField(tr("标题"), text: $title, axis: .vertical)
                    TextField(tr("作者"), text: $author)
                    TextField(tr("多个标签用逗号分隔"), text: $tags, axis: .vertical)
                } footer: { Text(tr("只修改书库中的显示信息，源 PDF 不变。")) }
                Button(tr("恢复原始信息"), role: .destructive) { save(nil) }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .navigationTitle(tr("编辑漫画信息")).navigationBarTitleDisplayMode(.inline)
            .onAppear {
                title = file.title
                author = file.author
                tags = file.tags.joined(separator: ", ")
                cover = file.coverIndex
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("保存")) {
                        let values = tags.split { ",，\n、".contains($0) }
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        save(ShelfMetadata(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                           author: author, tags: values, cover: cover))
                    }
                }
            }
        }
    }

    private func save(_ record: ShelfMetadata?) {
        do {
            try library.updateArrangement {
                var map = $0.metadata ?? [:]
                map[file.id] = record
                $0.metadata = map
            }
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

enum BookGrouping: String, CaseIterable {
    case series = "系列", versions = "版本", author = "作者"

    struct Group: Identifiable {
        let id: String
        let files: [LocalPDF]
    }

    func key(_ file: LocalPDF) -> String {
        if self == .author { return file.author.trimmingCharacters(in: .whitespacesAndNewlines) }
        var name = file.title.precomposedStringWithCompatibilityMapping
        for pattern in [#"(?i)\[(?:JMComic|PicACG)\s+\w+\](?:\s*\(\d+\))?$"#,
                        #"(?i)[\[(][^\]\)]*(?:汉化|漢化|翻译|翻譯|无修|無修|中文|英文|原版|修正版|translated|english|digital|日本語)[^\]\)]*[\])]"#,
                        #"(?i)\s*(?:汉化版|漢化版|原版|修正版|中文版|英文版|無修正|无修正)\s*$"#] {
            name = name.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        if self == .series {
            name = name.replacingOccurrences(of: #"(?i)\s*[-–—#]?\s*(?:第\s*|vol(?:ume)?\.?\s*|ch(?:apter)?\.?\s*)?\d{1,4}(?:\.\d+)?\s*[話话巻卷部集章册冊]?\s*$"#,
                                              with: "", options: .regularExpression)
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func groups(_ files: [LocalPDF]) -> [Group] {
        let groups = Dictionary(grouping: files) { key($0).lowercased() }
        return groups.compactMap { key, values -> Group? in
            guard !key.isEmpty, values.count > 1 || self == .author, let first = values.first else { return nil }
            let ordered = values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return Group(id: self.key(first), files: ordered)
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

struct BookInsightsView: View {
    let store: AppStore
    let files: [LocalPDF]
    @ObservedObject var library: LocalPDFLibraryState
    @State private var grouping = BookGrouping.series
    @State private var groups = [BookGrouping.Group]()
    @State private var processing = false
    @State private var progress = ""
    @State private var request = false
    @State private var work: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Picker(tr("智能分组"), selection: $grouping) {
                    ForEach(BookGrouping.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }.pickerStyle(.segmented)
                Section {
                    if processing {
                        Button(tr("停止")) { work?.cancel() }
                    } else {
                        Button(tr("补全缺失信息")) { request = true }
                    }
                    if !progress.isEmpty { Text(progress).font(.footnote) }
                } footer: { Text(tr("根据标题和作者分组，识别结果不会改动文件。")) }
                ForEach(groups) { group in
                    DisclosureGroup {
                        ForEach(group.files) { file in
                            NavigationLink {
                                ContinuousPDFReader(file: file, reading: library.reading, startPage: nil,
                                                    onSaveFailure: { progress = $0 })
                            } label: {
                                HStack {
                                    PDFPageImage(url: file.url, index: file.coverIndex, width: 150)
                                        .frame(width: 40, height: 56).clipped()
                                    Text(file.title).lineLimit(2)
                                }
                            }
                        }
                    } label: {
                        HStack { Text(group.id); Spacer(); Text(group.files.count.formatted()).foregroundStyle(.secondary) }
                    }
                }
                if groups.isEmpty { Text(tr("暂无匹配分组")).foregroundStyle(.secondary) }
            }
            .navigationTitle(tr("智能分组")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { work?.cancel(); dismiss() } } }
            .task(id: grouping) { await regroup() }
            .alert(tr("从已登录的平台查询缺失的标题、作者和标签？"), isPresented: $request) {
                Button(tr("取消"), role: .cancel) {}
                Button(tr("确认")) { work = Task { await fill() } }
            }
        }.onDisappear { work?.cancel() }
    }

    private func regroup() async {
        let mode = grouping
        let metadata = library.arrangement.metadata ?? [:]
        let currentFiles = files
        let result = await Task.detached(priority: .userInitiated) {
            mode.groups(currentFiles.map { metadata[$0.id]?.applying(to: $0) ?? $0 })
        }.value
        if !Task.isCancelled && grouping == mode { groups = result }
    }

    private func fill() async {
        processing = true
        defer { processing = false }
        var map = library.arrangement.metadata ?? [:]
        var updated = 0, skipped = 0
        for (i, file) in files.enumerated() {
            if Task.isCancelled { break }
            progress = "\(i+1) / \(files.count)"
            guard let comic = file.comic, let owner = store.accountForComics(on: comic.source),
                  let client = store.clients[owner] else { skipped += 1; continue }
            var entry = map[file.id] ?? ShelfMetadata()
            let previous = entry
            if file.tags.isEmpty || file.title == file.url.deletingPathExtension().lastPathComponent {
                if let full = try? await client.downloadMetadata(for: comic) {
                    if entry.title == nil && !full.title.isEmpty { entry.title = full.title }
                    if entry.tags == nil && file.tags.isEmpty && !full.tags.isEmpty { entry.tags = full.tags }
                }
            }
            if file.author.isEmpty, let names = try? await client.authors(for: comic), !names.isEmpty {
                entry.author = names.joined(separator: " / ")
            }
            guard !Task.isCancelled else { break }
            if entry != previous { map[file.id] = entry; updated += 1 }
            else { skipped += 1 }
        }
        do {
            try library.updateArrangement { $0.metadata = map }
            progress = String(format: tr("已更新 %ld · 跳过 %ld"), updated, skipped)
            await regroup()
        } catch { progress = error.localizedDescription }
    }
}

struct ReadingStatisticsView: View {
    let files: [LocalPDF]
    @ObservedObject var reading: PDFReadingStore
    @State private var monthly = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let month = monthly ? PDFReadingStore.month(.now) : nil
        let items = reading.history(in: files).filter { row in
            month == nil || PDFReadingStore.month(row.date) == month || reading.seconds(row.id, month: month) > 0
        }
        let seconds = items.reduce(0) { $0 + reading.seconds($1.id, month: month) }
        let counts = Dictionary(grouping: items.flatMap(\.file.tags), by: { $0 }).mapValues(\.count)
        let popular = counts.keys.sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
        return NavigationStack {
            Form {
                Picker(tr("阅读统计"), selection: $monthly) {
                    Text(tr("本月")).tag(true)
                    Text(tr("全部")).tag(false)
                }.pickerStyle(.segmented)
                LabeledContent(tr("阅读时长"), value: String(format: tr("%ld 分钟"), seconds / 60))
                LabeledContent(tr("读过的漫画"), value: items.count.formatted())
                LabeledContent(tr("已读完"), value: items.filter(\.finished).count.formatted())
                Section(tr("常读标签")) {
                    ForEach(popular.prefix(10), id: \.self) { tag in
                        LabeledContent(tag, value: (counts[tag] ?? 0).formatted())
                    }
                }
            }
            .navigationTitle(tr("阅读统计")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
        }
    }
}
