import SwiftUI
import CoreGraphics
import PDFKit
import CoreTransferable
import UniformTypeIdentifiers

struct DeveloperSettingsView: View {
    @ObservedObject var store: AppStore

    private func developerFlag(_ key: WritableKeyPath<Preferences, Bool?>) -> Binding<Bool> {
        Binding(get: { store.preferences[keyPath: key] == true }, set: { enabled in
            var options = store.preferences
            options[keyPath: key] = enabled
            store.savePreferences(options)
        })
    }

    var body: some View {
        Form {
            Section {
                Toggle(tr("在线预览"), isOn: developerFlag(\.onlinePreviewEnabled))
                    .settingsSwitchTint().accessibilityIdentifier("enableOnlinePreview")
                Toggle(tr("下载码分享"), isOn: developerFlag(\.downloadCodeEnabled))
                    .settingsSwitchTint().accessibilityIdentifier("enableDownloadCode")
                Toggle(tr("高级筛选"), isOn: developerFlag(\.advancedFilterEnabled))
                    .settingsSwitchTint().accessibilityIdentifier("enableAdvancedFilter")
                Toggle(tr("漫画合集"), isOn: developerFlag(\.pdfCollectionsEnabled))
                    .settingsSwitchTint().accessibilityIdentifier("enablePDFCollections")
            }
            Section(tr("漫画亮度")) {
                ComicBrightnessSlider(store: store)
            }
        }.navigationTitle(tr("开发者功能")).navigationBarTitleDisplayMode(.inline)
    }
}

private struct ComicBrightnessSlider: View {
    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var position: Double
    @State private var isEditing = false

    init(store: AppStore) {
        self.store = store
        _position = State(initialValue: Double(store.preferences.comicBrightnessLevel))
    }

    private var level: Int { Int(position.rounded()) }

    var body: some View {
        Slider(value: $position, in: 1...3) {
            Text(tr("漫画亮度"))
        } minimumValueLabel: {
            Text("1")
        } maximumValueLabel: {
            Text("3")
        } onEditingChanged: { editing in
            isEditing = editing
            if !editing { saveLevel() }
        }
        .settingsSwitchTint()
        .accessibilityValue(String(format: tr("%ld 档"), level))
        .accessibilityIdentifier("comicBrightnessSlider")
        .onChangeCompat(of: position) { _, _ in
            if !isEditing { saveLevel() }
        }
        let percent = Int(Preferences.comicBrightnessMultiplier(for: level) * 100)
        Text(String(format: tr("%ld 档 · %ld%% 亮度"), level, percent) + (colorScheme == .dark ? "" : tr("（仅深色模式生效）")))
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func saveLevel() {
        let selected = level
        if position != Double(selected) { position = Double(selected) }
        guard selected != store.preferences.comicBrightnessLevel else { return }
        var preferences = store.preferences
        preferences.comicBrightness = selected
        if !store.savePreferences(preferences) {
            position = Double(store.preferences.comicBrightnessLevel)
        }
    }
}

private enum PDFSort: String, CaseIterable {
    case time = "按时间排序", pages = "按页数排序", size = "按大小排序"
}

private struct PDFSortSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Binding var sort: PDFSort

    var body: some View {
        VStack(spacing: 14) {
            Text(tr("排序")).font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 24)

            HStack {
                Text(tr("排序方式"))
                Spacer()
                Picker(tr("排序方式"), selection: $sort) {
                    ForEach(PDFSort.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(.secondary)
                .accessibilityIdentifier("localPDFSortPicker")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))

            Button { dismiss() } label: {
                Text(tr("完成")).font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(.primary)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
        .presentationDetents([.height(216), .medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct PDFMenuState: Equatable {
    let features: ShelfFeatures
    let tools: [Bool]
    let usesThumbnails: Bool
    let categorizes: Bool
}

private enum LocalPDFLoader {
    static func identities() async -> [Comic] {
        await Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: DiskStore.documents, includingPropertiesForKeys: nil)) ?? []
            return files.compactMap { url -> Comic? in
                guard url.pathExtension.lowercased() == "pdf", let key = DownloadCatalog.key(filename: url.lastPathComponent) else { return nil }
                let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let platform = ComicPlatform(rawValue: parts[0]) else { return nil }
                return Comic(id: parts[1], title: url.deletingPathExtension().lastPathComponent, platform: platform)
            }
        }.value
    }
    private struct Metadata: Codable, Equatable {
        let bytes: Int
        let date: Date
        let title: String?
        let tags: [String]
        let pages: Int
    }
    private static let covers: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    static func scan(comics: [Comic]) async throws -> [LocalPDF] {
        try await Task.detached(priority: .userInitiated) {
            let files = try FileManager.default.contentsOfDirectory(at: DiskStore.documents,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey], options: [.skipsHiddenFiles])
            let known = Dictionary(comics.map { (DownloadCatalog.key($0), $0) }, uniquingKeysWith: { first, second in first.tags.count >= second.tags.count ? first : second })
            let indexURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("local-pdf-metadata-v1.plist")
            let prior = (try? PropertyListDecoder().decode([String: Metadata].self, from: Data(contentsOf: indexURL))) ?? [:]
            var index = [String: Metadata]()
            let rows = files.compactMap { url -> LocalPDF? in
                guard url.pathExtension.lowercased() == "pdf",
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
                let key = DownloadCatalog.key(filename: url.lastPathComponent)
                let comic = key.flatMap { known[$0] }
                let date = values.contentModificationDate ?? values.creationDate ?? .distantPast
                let bytes = values.fileSize ?? 0
                let row: Metadata
                if let cached = prior[url.lastPathComponent], cached.bytes == bytes, cached.date == date {
                    row = cached
                } else {
                    guard let document = PDFDocument(url: url) else { return nil }
                    let attributes = document.documentAttributes ?? [:]
                    let keywords = attributes[PDFDocumentAttribute.keywordsAttribute] as? [String]
                        ?? (attributes[PDFDocumentAttribute.keywordsAttribute] as? String)?.components(separatedBy: CharacterSet(charactersIn: ",;、\n")) ?? []
                    row = Metadata(bytes: bytes, date: date, title: attributes[PDFDocumentAttribute.titleAttribute] as? String,
                                   tags: keywords, pages: document.pageCount)
                }
                index[url.lastPathComponent] = row
                let tags = Set((comic?.tags ?? []) + row.tags).filter { !$0.isEmpty }.sorted()
                return LocalPDF(url: url, title: comic?.title ?? row.title ?? url.deletingPathExtension().lastPathComponent,
                    comicID: comic?.id ?? key?.components(separatedBy: ":").last ?? "",
                    platform: comic?.source ?? key.flatMap { ComicPlatform(rawValue: $0.components(separatedBy: ":")[0]) },
                    tags: tags,
                    pages: row.pages, bytes: Int64(bytes), date: date)
            }
            if index != prior { try? PropertyListEncoder().encode(index).write(to: indexURL, options: [.atomic, .completeFileProtection]) }
            return rows
        }.value
    }

    static func image(url: URL, page: Int, width: Int) async throws -> CGImage {
        guard page == 0, width <= 360 else { return try await PDFPageLayout.image(url: url, page: page, width: width) }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(date)|\(width)" as NSString
        if let image = covers.object(forKey: key)?.cgImage { return image }
        let image = try await PDFPageLayout.image(url: url, page: page, width: width)
        covers.setObject(UIImage(cgImage: image), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

private enum PDFLibrarySheet: Identifiable {
    case filter, collections(Set<String>), cleanup, privateShelf, stats, insights, metadata(LocalPDF)
    case reader(LocalPDF, page: Int?), history, details(LocalPDF), downloadCode(ComicDownloadCode.Share), share(PDFShareRequest)
    var id: String {
        switch self {
        case .reader(let file, _): "reader:" + file.id
        case .privateShelf: "private"
        case .stats: "stats"
        case .metadata(let file): "metadata:" + file.id
        case .insights: "insights"
        case .filter: "filter"
        case .collections: "collections"
        case .cleanup: "cleanup"
        case .history: "history"
        case .details(let file): "details:" + file.id
        case .downloadCode(let share): "downloadCode:" + share.id.uuidString
        case .share(let request): "share:" + request.id.uuidString
        }
    }
}

private struct PDFDeletionRequest {
    let files: [LocalPDF]
    var isBatch = false
}

struct PDFLibraryView: View {
    // Files and reader state change through explicit reloads, not download ticks.
    let store: AppStore
    let isActive: Bool
    let usesThumbnails: Bool
    let onAuthor: (Comic?) -> Void
    let bottomInset: CGFloat
    @ObservedObject private var library: LocalPDFLibraryState
    @Environment(\.appLayout) private var layout
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var searchVisible = false
    @State private var sort: PDFSort = .time
    private let features: ShelfFeatures
    @AppStorage("continueVisible") private var showRecent = true
    @AppStorage("randomVisible") private var showRandom = true
    @AppStorage("insightsVisible") private var showInsights = true
    @AppStorage("statisticsVisible") private var showStats = true
    @State private var shelfFilter = ShelfFilter()
    private var activeFilter: ShelfFilter { features.permitted(shelfFilter) }
    @State private var loading = false
    @State private var failure: String?
    @State private var sheet: PDFLibrarySheet?
    @State private var showSortSettings = false
    @State private var deletion: PDFDeletionRequest?
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var busy = Set<String>()
    @State private var actionFailure: String?
    @State private var fileRevision = 0
    @FocusState private var searchFocused: Bool
    private var files: [LocalPDF] { library.files }
    private var displaysThumbnails: Bool { library.arrangement.categorizes || usesThumbnails }
    private var selectionBottomPadding: CGFloat { max(6, bottomInset - 6) }

    private struct CategorySource: Equatable {
        let files: [LocalPDF]
        let favorites: Set<String>
        let ready: Bool
    }
    init(store: AppStore, isActive: Bool, usesThumbnails: Bool, bottomInset: CGFloat, onAuthor: @escaping (Comic?) -> Void) {
        self.store = store
        self.isActive = isActive
        self.usesThumbnails = usesThumbnails
        self.bottomInset = bottomInset
        self.onAuthor = onAuthor
        library = store.pdfLibrary
        features = ShelfFeatures(store.preferences)
    }
    private var permittedFiles: [LocalPDF] {
        let blocked = store.blacklistedComicKeys
        let metadata = library.arrangement.metadata ?? [:]
        return files.compactMap { file in
            guard library.isVisible(file.id), !blocked.contains(file.comicKey) else { return nil }
            return metadata[file.id]?.applying(to: file) ?? file
        }
    }
    private var visibleFiles: [LocalPDF] { permittedFiles.filter { !library.arrangement.isPrivate($0) } }
    private func visible(in candidates: [LocalPDF]) -> [LocalPDF] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = activeFilter
        let progress: [String: PDFReadingItem] = filter.reading == .any ? [:] : Dictionary(uniqueKeysWithValues:
            library.reading.history(in: files).map { ($0.id, $0) })
        let normalized = ComicSearchQuery.normalizedTag(text)
        let filtered = candidates.filter { file in
            guard filter.accepts(file, collections: library.arrangement.collections ?? [:], progress: progress[file.id]) else { return false }
            guard !text.isEmpty else { return true }
            if text.hasPrefix("#") || text.hasPrefix("＃") {
                let tag = ComicSearchQuery.normalizedTag(String(text.dropFirst()))
                return !tag.isEmpty && file.tags.contains { ComicSearchQuery.normalizedTag($0) == tag }
            }
            let number = normalized.hasPrefix("jm") ? String(normalized.dropFirst(2)).trimmingCharacters(in: .whitespaces) : normalized
            return ComicSearchQuery.normalizedTag(file.title).contains(normalized) || (!file.comicID.isEmpty && file.comicID == number)
        }
        return filtered.sorted { left, right in
            switch sort {
            case .time: if left.date != right.date { return left.date > right.date }
            case .pages: if left.pages != right.pages { return left.pages > right.pages }
            case .size: if left.bytes != right.bytes { return left.bytes > right.bytes }
            }
            return left.url.lastPathComponent.localizedStandardCompare(right.url.lastPathComponent) == .orderedAscending
        }
    }
    var body: some View {
        let available = visibleFiles
        let displayed = visible(in: available)
        let selected = selection.isEmpty ? [] : available.filter { selection.contains($0.id) && !busy.contains($0.id) }
        let categorySource = CategorySource(files: available,
                                            favorites: library.arrangement.favorites, ready: library.hasScannedFiles)
        return VStack(spacing: 6) {
            HStack(spacing: 18) {
                Button { searchVisible.toggle(); searchFocused = searchVisible } label: { Label(tr("搜索"), systemImage: "magnifyingglass") }
                    .accessibilityIdentifier("openLocalPDFSearch")
                Spacer()
                if selecting {
                    Button(tr("完成"), action: finishSelection)
                        .accessibilityIdentifier("finishPDFSelection")
                } else {
                    StableControl(key: PDFMenuState(features: features, tools: [showStats, showRandom, showInsights], usesThumbnails: usesThumbnails, categorizes: library.arrangement.categorizes)) {
                        Menu {
                            AppButton(tr("选择"), systemImage: "checkmark.circle") {
                                searchFocused = false
                                selection.removeAll()
                                withAnimation(reduceMotion ? nil : .default) { selecting = true }
                            }
                            AppButton(tr("阅读历史"), systemImage: "clock.arrow.circlepath") { sheet = .history }
                                .accessibilityIdentifier("openPDFHistory")
                            if features.collections {
                                AppButton(tr("漫画合集"), systemImage: "folder") { sheet = .collections([]) }
                            }
                            if features.filters {
                                AppButton(tr("高级筛选"), systemImage: "line.3.horizontal.decrease.circle") { sheet = .filter }
                            }
                            Menu {
                                if showInsights { AppButton(tr("智能分组"), systemImage: "rectangle.3.group") { sheet = .insights } }
                                if showStats { AppButton(tr("阅读统计"), systemImage: "chart.bar") { sheet = .stats } }
                                AppButton(tr("私密合集"), systemImage: "lock") { sheet = .privateShelf }
                                AppButton(tr("回收站与清理"), systemImage: "trash") { sheet = .cleanup }
                            } label: { Label(tr("书库管理"), systemImage: "books.vertical") }
                            if showRandom {
                            AppButton(tr("随机阅读"), systemImage: "shuffle") {
                                let rows = visible(in: visibleFiles)
                                let read = Set(library.reading.history(in: rows).map(\.id))
                                if let file = rows.filter({ !read.contains($0.id) }).randomElement() ?? rows.randomElement() {
                                    sheet = .reader(file, page: nil)
                                }
                            }
                            }
                            let categorized = library.arrangement.categorizes
                            AppButton(tr("分类"), systemImage: categorized ? "checkmark" : "circle") {
                                updateArrangement { $0.categorizes.toggle() }
                            }
                            .accessibilityValue(categorized ? tr("已开启") : tr("已关闭"))
                            PreviewModeMenuButton(store: store, usesThumbnails: displaysThumbnails, showsIcon: false)
                                .disabled(library.arrangement.categorizes)
                            Divider()
                            AppButton(tr("排序"), systemImage: "arrow.up.arrow.down") { showSortSettings = true }
                        } label: { Label(tr("更多"), systemImage: "ellipsis.circle") }
                        .menuOrder(.fixed)
                        .accessibilityIdentifier("localPDFMore")
                    }.equatable()
                }
            }.libraryControlRow().tint(.primary).padding(.horizontal, layout.sideInset)
            if activeFilter.active {
                HStack {
                    Button { sheet = features.filters ? .filter : .collections([]) } label: {
                        Label(activeFilter.collection ?? tr("高级筛选"), systemImage: "line.3.horizontal.decrease.circle.fill")
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(tr("重置")) { shelfFilter = ShelfFilter() }
                }.font(.subheadline).padding(.horizontal, layout.sideInset)
            }
            if searchVisible {
                LibrarySearchField(prompt: tr("漫画名、JM 号或 #标签"), query: $query,
                                   focused: $searchFocused, fieldID: "localPDFSearch",
                                   submitID: "submitLocalPDFSearch") { searchFocused = false }
                    .padding(.horizontal, layout.sideInset)
            }
            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 10) {
                    Color.clear.frame(height: 0).id("pdfTop")
                    if !library.hasScannedFiles && failure == nil { ProgressView(tr("正在读取 PDF…")).tint(.primary).padding(32) }
                    else if displayed.isEmpty && (!library.arrangement.categorizes || failure != nil) {
                        AppEmptyView(failure.map { tr($0) } ?? (query.isEmpty ? tr("这里还没有 PDF") : tr("没有匹配的 PDF")), systemImage: "doc.richtext",
                            description: Text(query.isEmpty ? tr("将 PDF 放入软件文件根目录，无需新建文件夹。") : tr("标签搜索必须以 # 开头；无标签元数据的 PDF 可按漫画名或 JM 号搜索。")))
                    }
                    if showRecent && !available.isEmpty && query.isEmpty && !selecting && !activeFilter.active {
                        PDFContinueReadingSection(reading: library.reading, files: available,
                                                  expanded: categoryBinding("reading")) { item in
                            sheet = .reader(item.file, page: item.page)
                        }
                    }
                    if library.arrangement.categorizes, let index = library.categoryIndex {
                        categoryList(index.categories(for: displayed))
                    } else {
                        let pinned = displayed.filter { library.arrangement.isMarked($0) }
                        let remaining = displayed.filter { !library.arrangement.isMarked($0) }
                        if !pinned.isEmpty {
                            Label(tr("置顶"), systemImage: "pin").font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            pdfGrid(pinned)
                            if !remaining.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    Divider()
                                    Text(tr("未置顶")).font(.subheadline.weight(.semibold))
                                }.padding(.top, 16).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        pdfGrid(remaining)
                    }
                    Text(String(format: tr("%ld 个 PDF · 根目录"), displayed.count)).font(.caption).foregroundStyle(.secondary).padding(.vertical)
                }
                .padding(.top, 8)
                .padding(.horizontal, layout.sideInset)
                .padding(.bottom, selecting ? selectionBottomPadding + 60 : 48)
            }.accessibilityIdentifier("localPDFScroll").scrollIndicators(.hidden)
                .refreshable { await reload() }
                .libraryScrollEdges()
                .modifier(PDFScrollMemory(library: library, active: isActive))
                .onChangeCompat(of: library.topRequest) { _, _ in
                    library.scrollOffset = 0
                    withAnimation(.default) { reader.scrollTo("pdfTop", anchor: .top) }
                }
            }
        }
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    if selecting {
                        selectionEdgeBackdrop
                            .transition(.opacity)
                    }
                    floatingSelectionControls(selected)
                        .padding(.bottom, selectionBottomPadding)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea(.container, edges: .bottom)
            }
            .scrollDismissesKeyboard(.interactively)
            .task(id: isActive) {
                if isActive { await reload(); handleResumeRequest() }
            }
            .onChangeCompat(of: library.resumeRequested) { _, _ in handleResumeRequest() }
            .task {
                let root = library.trashURL
                _ = await Task.detached(priority: .utility) { try? PDFTrash.entries(in: root) }.value
            }
            .onChangeCompat(of: isActive) { _, active in if !active { finishSelection(); deletion = nil } }
            .onChangeCompat(of: features) { _, options in
                shelfFilter = options.permitted(shelfFilter)
                if case .filter = sheet, !options.filters { sheet = nil }
                if case .collections = sheet, !options.collections { sheet = nil }
            }
            .sheet(isPresented: $showSortSettings) { PDFSortSettings(sort: $sort) }
            .task(id: categorySource) {
                guard categorySource.ready else { return }
                await library.prepareCategories(for: categorySource.files)
            }
            .onChangeCompat(of: scenePhase) { _, phase in
                if phase == .active, case nil = sheet { Task { await reload() } }
            }
            .alert(tr("操作未完成"), isPresented: Binding(get: { actionFailure != nil }, set: { if !$0 { actionFailure = nil } })) {
                Button(tr("好"), role: .cancel) { actionFailure = nil }
            } message: { Text(tr(actionFailure ?? "")) }
            .sheet(item: $sheet, onDismiss: { Task { await reload() } }) { content in
                Group {
                switch content {
                case .reader(let file, let page):
                    NavigationStack {
                        ContinuousPDFReader(file: file, reading: library.reading, startPage: page,
                                            onSaveFailure: { actionFailure = $0 })
                    }
                case .filter:
                    if features.filters {
                        ShelfFilterView(filter: $shelfFilter, names: features.collections ? (library.arrangement.collections ?? [:]).keys.sorted() : [])
                    }
                case .collections(let keys):
                    if features.collections { ShelfCollectionsView(library: library, selected: keys, filter: $shelfFilter) }
                case .privateShelf:
                    PrivateShelfView(library: library, files: permittedFiles)
                case .metadata(let file):
                    MetadataEditor(file: file, library: library)
                case .insights:
                    BookInsightsView(store: store, files: available, library: library)
                case .stats:
                    ReadingStatisticsView(files: available, reading: library.reading)
                case .cleanup:
                    ShelfCleanupView(library: library, files: available, store: store)
                case .history:
                    PDFReadingHistoryView(reading: library.reading, files: available)
                case .details(let file): PDFCoverDetails(file: file)
                case .downloadCode(let share): DownloadCodeShareView(share: share)
                case .share(let request):
                    PDFShareSheet(request: request) { error in
                        if case .share(let current) = sheet, current.id == request.id { sheet = nil }
                        if let error { actionFailure = error.localizedDescription }
                    }
                }
                }.preferredColorScheme(store.preferences.colorScheme)
                    .tint(store.preferences.accent)
            }
    }
    private func pdfGrid<Files: RandomAccessCollection>(_ files: Files) -> some View where Files.Element == LocalPDF {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: displaysThumbnails ? 3 : 1), spacing: 10) {
            ForEach(files) { file in pdfRow(file) }
        }
    }

    private func categoryList(_ groups: [PDFCategory]) -> some View {
        LazyVStack(spacing: 6) {
            ForEach(groups) { group in
                let expanded = library.expandedCategories.contains(group.id)
                VStack(spacing: 0) {
                    DisclosureGroup(isExpanded: categoryBinding(group.id)) {
                        Group {
                            if group.files.isEmpty {
                                Text(tr("暂无置顶")).font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
                            } else {
                                pdfGrid(group.files)
                            }
                        }
                        .padding(.top, 6)
                        .allowsHitTesting(expanded)
                        .accessibilityHidden(!expanded)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: group.id == "favorites" ? "pin" : "folder").frame(width: 24)
                            Text(group.id == "other" || group.id == "favorites" ? tr(group.title) : group.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(group.files.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                    }
                    .disclosureGroupStyle(PDFCategoryDisclosureStyle(identifier: group.id))
                }
            }
        }
    }

    private func categoryBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { library.expandedCategories.contains(id) }, set: { value in
            if value != library.expandedCategories.contains(id) { toggleCategory(id) }
        })
    }

    private func toggleCategory(_ id: String) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            library.toggleCategory(id)
        }
    }

    private func updateArrangement(_ update: (inout PDFShelfArrangement) -> Void) {
        do { try library.updateArrangement(update) }
        catch { actionFailure = error.localizedDescription }
    }

    private var selectionEdgeBackdrop: some View {
        let edgeColor: Color = colorScheme == .dark ? .black : Color(uiColor: .systemBackground)
        return ZStack {
            Rectangle().fill(Color(uiColor: .systemGroupedBackground))
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.75), location: 0.55),
                        .init(color: .black, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: edgeColor.opacity(0.25), location: 0.42),
                .init(color: edgeColor.opacity(0.78), location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .frame(height: selectionBottomPadding + 68)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func floatingSelectionControls(_ selected: [LocalPDF]) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *), !AppAppearance.forceTraditional {
            GlassEffectContainer(spacing: 16) {
                if selecting { selectionBar(selected).transition(.blurReplace) }
            }
        } else if #available(iOS 17, *) {
            if selecting { selectionBar(selected).transition(.blurReplace) }
        } else {
            if selecting { selectionBar(selected).transition(.opacity) }
        }
        #else
        if selecting { selectionBar(selected).transition(.opacity) }
        #endif
    }

    private func selectionBar(_ selected: [LocalPDF]) -> some View {
        HStack(spacing: 12) {
            Menu {
                if store.preferences.downloadCodeEnabled == true {
                    AppButton(tr("分享下载码"), systemImage: "number") {
                        do { sheet = .downloadCode(try ComicDownloadCode.share(files: selected)) }
                        catch { actionFailure = error.localizedDescription }
                    }.accessibilityIdentifier("shareDownloadCode")
                }
                if features.collections {
                    AppButton(tr("加入合集"), systemImage: "folder.badge.plus") {
                        sheet = .collections(Set(selected.map(\.comicKey)))
                    }
                }
                AppButton(tr("收藏"), systemImage: "pin") {
                    updateArrangement { arrangement in
                        for file in selected { arrangement.setMarked(true, file: file, files: files) }
                    }
                }
                AppButton(tr("分享"), systemImage: "square.and.arrow.up") { presentShare(selected) }
                    .accessibilityIdentifier("shareSelectedPDFs")
            } label: { selectionIcon("ellipsis") }
            .menuOrder(.fixed)
            .disabled(selected.isEmpty)
            .modifier(PDFSelectionControlStyle())
            .accessibilityLabel(tr("更多"))
            .accessibilityIdentifier("moreSelectedPDFs")
            Text(selected.isEmpty ? tr("选择项目") : String(format: tr("已选择 %ld 部漫画"), selected.count))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .shadow(color: Color(uiColor: .systemBackground).opacity(0.9), radius: 3)
                .allowsHitTesting(false)
                .accessibilityIdentifier("pdfSelectionCount")
            Button(role: .destructive) {
                deletion = PDFDeletionRequest(files: selected, isBatch: true)
            } label: {
                selectionIcon("trash")
            }
            .disabled(selected.isEmpty)
            .modifier(PDFSelectionControlStyle())
            .accessibilityLabel(tr("删除所选 PDF"))
            .accessibilityIdentifier("deleteSelectedPDFs")
            .popover(isPresented: deletionBinding(for: nil), attachmentAnchor: .rect(.bounds), arrowEdge: nil) {
                deletionContent
            }
        }
        .padding(.horizontal, layout.sideInset + 8)
    }

    private func selectionIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3.weight(.medium))
            .foregroundStyle(.primary)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }

    private func finishSelection() {
        withAnimation(reduceMotion ? nil : .default) { selecting = false }
    }

    private func pdfRow(_ file: LocalPDF) -> some View {
        let selected = selection.contains(file.id)
        return Button {
            if selecting {
                if selected { selection.remove(file.id) }
                else { selection.insert(file.id) }
            } else {
                sheet = .reader(file, page: nil)
            }
        } label: {
            if displaysThumbnails {
                ComicThumbnailFace(cardWidth: layout.thumbnailCardWidth) {
                    PDFPageImage(url: file.url, index: file.coverIndex, width: 360)
                }
                .overlay(alignment: .bottomTrailing) {
                    if selecting { selectionMark(selected).padding(11) }
                }
            } else {
            HStack(spacing: 12) {
                PDFPageImage(url: file.url, index: file.coverIndex, width: 160).frame(width: 48, height: 68).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    Text(file.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    Text(file.bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: AppLanguage.current.rawValue)))).font(.caption).foregroundStyle(.secondary)
                    Text(file.date, style: .date).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selecting { selectionMark(selected) }
                else { Image(systemName: "chevron.right").font(.caption) }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
            }
        }.buttonStyle(.plain).accessibilityLabel(file.title)
            .opacity(library.isDisliked(file.id) ? 0.42 : 1)
            .accessibilityIdentifier("localPDF-" + file.url.lastPathComponent)
            .accessibilityValue(selecting ? (selected ? tr("已选择") : tr("未选择")) : (library.isDisliked(file.id) ? tr("已拉入黑名单") : ""))
            .accessibilityAddTraits(selecting && selected ? .isSelected : [])
            .disabled(busy.contains(file.id))
            .contextMenu {
                StableControl(key: ComicContextMenuState(owner: ObjectIdentifier(store), account: store.account, comic: file.comic, reference: file.id + file.title + file.author + String(file.coverIndex) + file.tags.joined(), flags: [features.collections, selecting, library.arrangement.isMarked(file), library.isDisliked(file.id)])) {
                    if !selecting { pdfCardMenu(file).labelStyle(MonochromeControlLabelStyle()) }
                }.equatable()
            }
            .popover(isPresented: deletionBinding(for: file.id), attachmentAnchor: .rect(.bounds), arrowEdge: nil) {
                deletionContent
            }
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3.weight(.semibold))
            .foregroundStyle(selected ? store.preferences.accent : .primary)
            .padding(3)
            .background(.regularMaterial, in: Circle())
            .accessibilityHidden(true)
    }

    @ViewBuilder private func pdfCardMenu(_ file: LocalPDF) -> some View {
        let marked = library.arrangement.isMarked(file)
        Button {
            updateArrangement { $0.setMarked(!marked, file: file, files: library.files) }
        } label: { Label(marked ? tr("取消置顶") : tr("置顶"), systemImage: marked ? "pin.slash" : "pin") }
        if features.collections {
            AppButton(tr("加入合集"), systemImage: "folder.badge.plus") { sheet = .collections([file.comicKey]) }
        }
        AppButton(tr("分享"), systemImage: "square.and.arrow.up") { presentShare([file]) }
        Button { sheet = .details(file) } label: { Label(tr("详细信息"), systemImage: "info.circle") }
        AppButton(tr("编辑漫画信息"), systemImage: "pencil") { sheet = .metadata(file) }
        AppButton(tr("查看作者信息"), systemImage: "person.crop.circle") {
            onAuthor(file.platform.flatMap { platform in
                file.comicID.isEmpty ? nil : Comic(id: file.comicID, title: file.title, platform: platform)
            })
        }
        Button { addToBlacklist(file) } label: { Label(tr("拉入黑名单"), systemImage: "nosign") }
            .disabled(library.isDisliked(file.id))
        Button(role: .destructive) { deletion = PDFDeletionRequest(files: [file]) } label: {
            Label(tr("删除源文件"), systemImage: "trash")
        }
    }
    private func deletionBinding(for fileID: String?) -> Binding<Bool> {
        Binding(get: {
            isDeletionPresented(for: fileID)
        }, set: { presented in
            if !presented && isDeletionPresented(for: fileID) { deletion = nil }
        })
    }

    private func isDeletionPresented(for fileID: String?) -> Bool {
        guard let deletion else { return false }
        if let fileID { return !deletion.isBatch && deletion.files.first?.id == fileID }
        return deletion.isBatch
    }

    @ViewBuilder private var deletionContent: some View {
        if let request = deletion {
            ComicConfirmationPopover(
                title: request.isBatch ? tr("删除所选 PDF？") : tr("删除源PDF？"),
                message: tr("移入回收站，30 天内可恢复。"), tint: .red,
                identifier: "confirmDeletePDF", destructive: true, singleLine: false,
                confirmationLabel: request.isBatch ? String(format: tr("删除 %ld 个项目"), request.files.count) : tr("确认")
            ) {
                deletion = nil
                delete(request.files)
            }
        }
    }

    private func presentShare(_ selected: [LocalPDF]) {
        guard case nil = sheet else { return }
        guard !selected.isEmpty, selected.allSatisfy({ FileManager.default.fileExists(atPath: $0.url.path) }) else {
            actionFailure = tr("源 PDF 已不存在，请刷新后重试。")
            return
        }
        deletion = nil
        sheet = .share(PDFShareRequest(urls: selected.map(\.url)))
    }

    private func addToBlacklist(_ file: LocalPDF) {
        busy.insert(file.id)
        Task { @MainActor in
            defer { busy.remove(file.id) }
            do { try store.addPDFToBlacklist(file, cover: await cover(file)) }
            catch { actionFailure = error.localizedDescription }
        }
    }
    private func cover(_ file: LocalPDF) async -> Data? {
        let image = try? await LocalPDFLoader.image(url: file.url, page: 0, width: 180)
        return image.flatMap { UIImage(cgImage: $0).pngData() }
    }
    private func delete(_ requested: [LocalPDF]) {
        let present = Dictionary(uniqueKeysWithValues: visibleFiles.map { ($0.id, $0) })
        let targets = requested.filter { !busy.contains($0.id) && present[$0.id] == $0 }
        guard !targets.isEmpty else { return }
        let ids = Set(targets.map(\.id))
        busy.formUnion(ids)
        Task { @MainActor in
            defer { busy.subtract(ids) }
            var removed = Set<String>()
            var failures: [String] = []
            for file in targets {
                do {
                    try store.moveToTrash(file)
                    removed.insert(file.id)
                } catch {
                    failures.append(file.title + " · " + tr(error.localizedDescription))
                }
            }
            if !removed.isEmpty {
                fileRevision += 1
                library.updateFiles(files.filter { !removed.contains($0.id) })
                selection.subtract(removed)
                if selecting && selection.isEmpty { finishSelection() }
                store.scanDownloadDirectory()
            }
            if let first = failures.first {
                actionFailure = failures.count == 1 ? first : String(format: tr("有 %ld 个 PDF 未能删除。\n"), failures.count) + first
            }
        }
    }
    private func handleResumeRequest() {
        guard isActive, library.resumeRequested, library.hasScannedFiles, !loading else { return }
        library.resumeRequested = false
        if let recent = library.reading.history(in: visibleFiles).first(where: { $0.canContinue }) {
            sheet = .reader(recent.file, page: recent.page)
        } else {
            showRecent = true
            library.expandedCategories.insert("reading")
            library.topRequest += 1
        }
    }

    @MainActor private func reload() async {
        guard !loading else { return }
        loading = true; failure = nil
        defer { loading = false; handleResumeRequest() }
        let revision = fileRevision
        let identities = await LocalPDFLoader.identities()
        var comics = store.jobs.map(\.comic)
        for (account, library) in store.libraries {
            let known = library.favorites + library.excluded + (library.hiddenComics ?? [])
            comics += await ComicTagCache.persistent(account: account).restoring(known + identities)
        }
        do {
            let scanned = try await LocalPDFLoader.scan(comics: comics)
            try Task.checkCancellation()
            if fileRevision == revision {
                library.updateFiles(scanned)
            } else {
                library.updateFiles(scanned.filter { FileManager.default.fileExists(atPath: $0.url.path) })
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct PDFCoverDetails: View {
    let file: LocalPDF
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        PDFPageImage(url: file.url, index: file.coverIndex, width: 900)
                            .frame(maxWidth: .infinity)
                            .frame(height: AppLayout(width: geometry.size.width, height: geometry.size.height).previewHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                        Text(file.title).font(.title2.bold())
                        if !file.author.isEmpty { Text(file.author).font(.subheadline) }
                        Text(file.reference).foregroundStyle(.secondary)
                        if !file.tags.isEmpty { Text(file.tags.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
                        Text(file.url.lastPathComponent).font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Text(file.bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: AppLanguage.current.rawValue))))
                            Spacer()
                            Text(file.date, style: .date)
                        }.font(.footnote).foregroundStyle(.secondary)
                    }.padding().frame(maxWidth: 600).frame(maxWidth: .infinity)
                }
            }.navigationTitle(tr("封面详情")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Text(tr("完成")).foregroundStyle(.primary) }.tint(.primary) } }
        }
    }
}

private struct ReaderPageBounds: PreferenceKey {
    struct Candidate: Equatable {
        let index: Int
        let height: CGFloat
        let atEnd: Bool

        init?(index: Int, count: Int, frame: CGRect, viewport: CGRect) {
            let visible = frame.intersection(viewport).height
            guard visible > 0 else { return nil }
            self.index = index
            height = visible
            atEnd = index == count - 1 && frame.maxY <= viewport.maxY + 1 && frame.minY >= viewport.minY
        }
    }

    static var defaultValue: Candidate? { nil }
    static func reduce(value: inout Candidate?, nextValue: () -> Candidate?) {
        guard let next = nextValue() else { return }
        guard let best = value else { value = next; return }
        if next.atEnd || (!best.atEnd && (next.height > best.height ||
            (next.height == best.height && next.index < best.index))) { value = next }
    }
}

// Page changes while dragging shouldn't rebuild the picker for every crossed page.
private final class ReaderTracking {
    var page = 0
    var scrolling = false
}

struct ContinuousPDFReader: View {
    let file: LocalPDF
    let reading: PDFReadingStore
    let startPage: Int?
    let onSaveFailure: (String) -> Void
    var privateDocument = false

    var body: some View {
        ComicReader(document: .local(file), reading: reading, startPage: startPage,
                    onSaveFailure: onSaveFailure, privateDocument: privateDocument)
    }
}

struct ComicReader: View {
    let document: ReaderDocument
    let reading: PDFReadingStore
    let startPage: Int?
    let onSaveFailure: (String) -> Void
    var privateDocument = false

    @Environment(\.dismiss) private var dismiss
    @State private var ratios: [CGFloat] = []
    @State private var failure: String?
    @AppStorage("pdfRememberPage") private var rememberPage = false
    @State private var renderer = PDFReaderRenderer()
    @State private var tracking = ReaderTracking()
    @State private var currentPage = 0
    @State private var restored = false
    @State private var jumpTarget: Int?
    @State private var showBookmarks = false
    @State private var showOptions = false
    @State private var automatic = false
    @State private var activeSince: Date?
    @AppStorage("readerMode") private var mode = ReaderMode.vertical
    @AppStorage("readerSpread") private var spread = false
    @AppStorage("readerAutoSpeed") private var speed = 42.0
    @AppStorage("readerTrim") private var trim = false
    @AppStorage("readerEnhance") private var enhance = false
    @AppStorage("readerContrast") private var contrast = 1.0
    @AppStorage("privateReading") private var privateReading = false
    private var options: ReaderImageOptions {
        ReaderImageOptions(trim: trim, enhance: enhance, contrast: contrast)
    }
    @State private var pendingBookmark: Int?
    @State private var immersive = false
    @State private var showExitHint = false
    @Environment(\.colorScheme) private var readerScheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Only checkpoint on close or backgrounding, never rewrite the library while scrolling.
    private func savePosition() {
        guard restored, ratios.indices.contains(tracking.page), let since = activeSince else { return }
        activeSince = nil
        guard !privateReading, !privateDocument else { return }
        do { try reading.record(document.id, page: tracking.page, count: ratios.count, seconds: max(0, Date().timeIntervalSince(since))) }
        catch { onSaveFailure(error.localizedDescription) }
    }

    private func toggleImmersion() {
        guard restored, !showBookmarks else { return }
        withAnimation(reduceMotion ? nil : .default) {
            immersive.toggle()
            showExitHint = immersive
        }
    }

    private func go(to index: Int, proxy: ScrollViewProxy) {
        guard ratios.indices.contains(index) else { return }
        automatic = false
        jumpTarget = index
        tracking.page = index
        currentPage = index
        if mode == .vertical && !isSpread { proxy.scrollTo(index, anchor: .top) }
    }

    @State private var isSpread = false

    private func readerMenu(_ proxy: ScrollViewProxy) -> some View {
        Menu {
            Button { rememberPage.toggle() } label: {
                Label(tr("页数记忆"), systemImage: rememberPage ? "checkmark" : "circle")
            }
            .accessibilityValue(rememberPage ? tr("已开启") : tr("已关闭"))
            Menu {
                Picker(tr("页数定位"), selection: Binding(get: { currentPage }, set: { go(to: $0, proxy: proxy) })) {
                    ForEach(ratios.indices, id: \.self) { index in
                        Text(String(index + 1)).tag(index)
                    }
                }.pickerStyle(.inline)
            } label: { Label(tr("页数定位"), systemImage: "list.number") }
            .disabled(ratios.isEmpty)
            AppButton(tr("书签"), systemImage: "bookmark") { automatic = false; showBookmarks = true }
                .disabled(!restored)
                .accessibilityIdentifier("openPDFBookmarks")
            AppButton(tr("沉浸式阅读"), systemImage: "arrow.up.left.and.arrow.down.right") { toggleImmersion() }
                .disabled(!restored)
                .accessibilityIdentifier("enterPDFImmersion")
            AppButton(tr("阅读设置"), systemImage: "slider.horizontal.3") { automatic = false; showOptions = true }
            if mode == .vertical && !isSpread {
                AppButton(automatic ? tr("暂停滚动") : tr("自动滚动"), systemImage: automatic ? "pause" : "play") { automatic.toggle() }
                    .disabled(!restored)
            }
            Divider()
            Button { dismiss() } label: { Label(tr("关闭阅读"), systemImage: "xmark") }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(readerScheme == .dark ? Color.white : Color.black)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(tr("更多"))
        .accessibilityIdentifier(document.isOnline ? "onlineReaderMore" : "pdfReaderMore")
    }

    private func pages(in size: CGSize, proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(ratios.indices, id: \.self) { index in
                    ReaderBitmap(document: document, page: index, renderer: renderer, options: options,
                                 continuousWidth: size.width, viewportHeight: size.height, ratio: ratios[index])
                        .background(Color.white)
                        .accessibilityElement(children: document.isOnline ? .contain : .ignore)
                        .accessibilityLabel(tr("漫画页面"))
                        .accessibilityIdentifier((document.isOnline ? "onlineReaderPage-" : "pdfReaderPage-") + String(index))
                        .background {
                            GeometryReader { page in
                                Color.clear.preference(key: ReaderPageBounds.self,
                                    value: ReaderPageBounds.Candidate(index: index, count: ratios.count,
                                        frame: page.frame(in: .named("pdfViewport")),
                                        viewport: CGRect(origin: .zero, size: size)))
                            }
                        }
                        .id(index)
                }
            }
            .background { ReaderAutoScroll(speed: speed, running: $automatic).frame(width: 0, height: 0) }
        }
        .scrollIndicators(.hidden)
        .pdfReaderTopFade(immersive: immersive)
        .accessibilityIdentifier(document.isOnline ? "onlineComicReader" : "pdfContinuousReader")
        .onAppear {
            let page = restorePage()
            isSpread = false
            if page > 0 { go(to: page, proxy: proxy) }
        }
        .onPreferenceChange(ReaderPageBounds.self) { candidate in
            guard restored, let page = candidate?.index else { return }
            if let target = jumpTarget {
                if page == target { jumpTarget = nil }
                return
            }
            guard tracking.page != page else { return }
            tracking.page = page
            if !tracking.scrolling { currentPage = page }
        }
        .modifier(ReaderScrollPhase(tracking: tracking, selection: $currentPage))
        .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in
            if jumpTarget != nil { jumpTarget = nil }
        })
        .simultaneousGesture(SpatialTapGesture(count: 2, coordinateSpace: CoordinateSpace.named("pdfViewport")).onEnded { tap in
            if PDFReaderViewport.isCenter(tap.location, size: size) {
                toggleImmersion()
            }
        })
        .accessibilityAction(named: Text(immersive ? tr("退出沉浸式阅读") : tr("沉浸式阅读"))) {
            toggleImmersion()
        }
        .coordinateSpace(name: "pdfViewport")
    }

    @discardableResult private func restorePage() -> Int {
        if !restored {
            restored = true
            activeSince = .now
            let page = reading.initialPage(for: document.id, count: ratios.count, requested: startPage,
                                            remember: rememberPage && !privateReading && !privateDocument)
            currentPage = page
            tracking.page = page
        }
        return tracking.page
    }

    private func paged(in size: CGSize, double: Bool) -> some View {
        let step = double ? 2 : 1
        let groups = (ratios.count + step - 1) / step
        return TabView(selection: Binding(get: { currentPage / step }, set: { group in
            let index = group * step
            guard ratios.indices.contains(index) else { return }
            currentPage = index
            tracking.page = index
            jumpTarget = nil
        })) {
            ForEach(0..<groups, id: \.self) { group in
                HStack(spacing: 0) {
                    ForEach(0..<step, id: \.self) { distance in
                        let index = group * step + distance
                        if ratios.indices.contains(index) {
                            ReaderBitmap(document: document, page: index, renderer: renderer, options: options, ratio: ratios[index])
                                .id(index)
                                .frame(width: size.width / CGFloat(step), height: size.height)
                        } else { Color.clear.frame(width: size.width / CGFloat(step)) }
                    }
                }.tag(group)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .environment(\.layoutDirection, mode == .reverse ? .rightToLeft : .leftToRight)
        .onAppear { automatic = false; isSpread = double; restorePage() }
        .onChangeCompat(of: double) { _, value in isSpread = value }
        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
            if PDFReaderViewport.isCenter(tap.location, size: size) { toggleImmersion() }
        })
    }

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { geometry in
                Group {
                    if let failure {
                        AppEmptyView(failure, systemImage: "doc.richtext")
                    } else if ratios.isEmpty {
                        ProgressView(document.isOnline ? tr("正在加载…") : tr("正在读取 PDF…")).tint(.primary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if mode == .vertical && !(spread && geometry.size.width > geometry.size.height) {
                        pages(in: geometry.size, proxy: proxy)
                    } else {
                        paged(in: geometry.size, double: spread && geometry.size.width > geometry.size.height)
                    }
                }
            }.background(.background)
                .modifier(ReaderScrubber(document: document, renderer: renderer, count: ratios.count) { go(to: $0, proxy: proxy) })
                .simultaneousGesture(TapGesture().onEnded { if automatic { automatic = false } })
                .sheet(isPresented: $showOptions) { ReaderOptions() }
                .overlay(alignment: .top) {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 12).onEnded { drag in
                            let distance = drag.translation
                            if distance.height > 52 && distance.height > abs(distance.width) * 1.5 {
                                dismiss()
                            }
                        })
                        .allowsHitTesting(!immersive)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .bottom) {
                    if showExitHint {
                        Text(tr("双击屏幕中央退出沉浸式阅读"))
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.bottom, 24)
                            .allowsHitTesting(false)
                            .task {
                                try? await Task.sleep(nanoseconds: 2_400_000_000)
                                guard !Task.isCancelled else { return }
                                withAnimation(reduceMotion ? nil : .default) { showExitHint = false }
                            }
                    }
                }
                .navigationTitle(document.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ReaderTrailingControl(scheme: readerScheme) { readerMenu(proxy) } }
                .readerToolbarAppearance(readerScheme)
                .toolbar(immersive ? .hidden : .visible, for: .navigationBar)
                .statusBarHidden(immersive)
                .presentationDragIndicator(immersive ? .hidden : .visible)
                .sheet(isPresented: $showBookmarks, onDismiss: {
                    if let target = pendingBookmark {
                        pendingBookmark = nil
                        go(to: target, proxy: proxy)
                    }
                }) {
                    PDFBookmarksView(document: document, renderer: renderer, reading: reading, currentPage: tracking.page, pageCount: ratios.count) {
                        pendingBookmark = $0
                    }
                }
                .onChangeCompat(of: phase) { _, value in
                    if value == .active && restored { activeSince = .now }
                    else if value != .active { automatic = false; savePosition() }
                }
                .onAppear { if restored { activeSince = .now } }
                .onDisappear { automatic = false; savePosition() }
                .task(id: document.id) {
                    guard ratios.isEmpty else { return }
                    do {
                        let pages = try await document.open(using: renderer)
                        try Task.checkCancellation()
                        ratios = pages
                    }
                    catch is CancellationError { }
                    catch { failure = error.localizedDescription }
                }
        }
    }
}

private struct ReaderScrollPhase: ViewModifier {
    let tracking: ReaderTracking
    @Binding var selection: Int

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase in
                tracking.scrolling = phase != .idle
                if phase == .idle && selection != tracking.page { selection = tracking.page }
            }
        } else { content }
    }
}

struct PDFPageImage: View {
    let url: URL
    let index: Int
    let width: Int
    @State private var image: CGImage?
    @State private var failure: String?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().comicImageBrightness() }
            else if let failure { Text(tr(failure)).font(.caption).foregroundStyle(.secondary).padding() }
            else { ProgressView().tint(.primary).frame(maxWidth: .infinity, minHeight: 64) }
        }.task(id: url.path + ":\(index):\(width)") {
            do {
                let rendered = try await LocalPDFLoader.image(url: url, page: index, width: width)
                try Task.checkCancellation()
                image = rendered
            } catch is CancellationError { } catch { failure = error.localizedDescription }
        }.onDisappear { image = nil }
    }
}

private struct PDFScrollMemory: ViewModifier {
    let library: LocalPDFLibraryState
    let active: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.modifier(PDFScrollPosition(library: library, active: active))
        } else { content }
    }
}

@available(iOS 18, *)
private struct PDFScrollPosition: ViewModifier {
    let library: LocalPDFLibraryState
    let active: Bool
    @State private var position = ScrollPosition(edge: .top)
    @State private var tracking = false
    func body(content: Content) -> some View {
        content.scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, offset in
                if active && tracking { library.scrollOffset = offset }
            }
            .onScrollPhaseChange { _, phase in
                if active && (phase == .tracking || phase == .interacting) { tracking = true }
            }
            .onChangeCompat(of: active) { _, visible in
                tracking = false
                if visible { position.scrollTo(y: library.scrollOffset) }
            }
            .onAppear {
                tracking = false
                if active { position.scrollTo(y: library.scrollOffset) }
            }
    }
}

private struct PDFSelectionControlStyle: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                .tint(.primary)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                .tint(.primary)
        }
    }
}
