import SwiftUI
import CoreGraphics
import PDFKit
import CoreTransferable
import UniformTypeIdentifiers

struct DeveloperSettingsView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Form {
            Section {
                Toggle("在线预览", isOn: Binding(get: { store.preferences.onlinePreviewEnabled == true }, set: { enabled in
                    var preferences = store.preferences
                    preferences.onlinePreviewEnabled = enabled
                    store.savePreferences(preferences)
                })).settingsSwitchTint().accessibilityIdentifier("enableOnlinePreview")
            }
            Section("漫画亮度") {
                ComicBrightnessSlider(store: store)
            }
        }.navigationTitle("开发者功能")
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
            Text("漫画亮度")
        } minimumValueLabel: {
            Text("1")
        } maximumValueLabel: {
            Text("3")
        } onEditingChanged: { editing in
            isEditing = editing
            if !editing { saveLevel() }
        }
        .settingsSwitchTint()
        .accessibilityValue("\(level) 档")
        .accessibilityIdentifier("comicBrightnessSlider")
        .onChangeCompat(of: position) { _, _ in
            if !isEditing { saveLevel() }
        }
        let percent = Int(Preferences.comicBrightnessMultiplier(for: level) * 100)
        Text("\(level) 档 · \(percent)% 亮度" + (colorScheme == .dark ? "" : "（仅深色模式生效）"))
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
            Text("排序").font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 24)

            HStack {
                Text("排序方式")
                Spacer()
                Picker("排序方式", selection: $sort) {
                    ForEach(PDFSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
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
                Text("完成").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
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
    static func scan(comics: [Comic]) async throws -> [LocalPDF] {
        try await Task.detached(priority: .userInitiated) {
            let files = try FileManager.default.contentsOfDirectory(at: DiskStore.documents,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey], options: [.skipsHiddenFiles])
            let known = Dictionary(comics.map { (DownloadCatalog.key($0), $0) }, uniquingKeysWith: { first, second in first.tags.count >= second.tags.count ? first : second })
            return files.compactMap { url -> LocalPDF? in
                guard url.pathExtension.lowercased() == "pdf",
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let document = PDFDocument(url: url) else { return nil }
                let key = DownloadCatalog.key(filename: url.lastPathComponent)
                let comic = key.flatMap { known[$0] }
                let attributes = document.documentAttributes ?? [:]
                let keywords = (attributes[PDFDocumentAttribute.keywordsAttribute] as? [String])
                    ?? (attributes[PDFDocumentAttribute.keywordsAttribute] as? String)?.components(separatedBy: CharacterSet(charactersIn: ",;、\n")) ?? []
                let tags = Set((comic?.tags ?? []) + keywords).filter { !$0.isEmpty }.sorted()
                return LocalPDF(url: url, title: comic?.title ?? (attributes[PDFDocumentAttribute.titleAttribute] as? String) ?? url.deletingPathExtension().lastPathComponent,
                    comicID: comic?.id ?? key?.components(separatedBy: ":").last ?? "",
                    platform: comic?.source ?? key.flatMap { ComicPlatform(rawValue: $0.components(separatedBy: ":")[0]) },
                    tags: tags,
                    pages: document.pageCount, bytes: Int64(values.fileSize ?? 0), date: values.contentModificationDate ?? values.creationDate ?? .distantPast)
            }
        }.value
    }

    static func image(url: URL, page: Int, width: Int) async throws -> CGImage {
        try await PDFPageLayout.image(url: url, page: page, width: width)
    }
}

private enum PDFLibrarySheet: Identifiable {
    case reader(LocalPDF), details(LocalPDF)
    var id: String {
        switch self {
        case .reader(let file): "reader:" + file.id
        case .details(let file): "details:" + file.id
        }
    }
}

private struct PDFDeletionRequest {
    let files: [LocalPDF]
    var isBatch = false
}

private struct SharedPDF: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { file in
            SentTransferredFile(file.url)
        }
    }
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
    @Namespace private var selectionGlass
    @State private var query = ""
    @State private var searchVisible = false
    @State private var sort: PDFSort = .time
    @State private var expandedCategories = Set<String>()
    @State private var categoryInTransition: String?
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
    }
    private var visible: [LocalPDF] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = files.filter { file in
            guard library.isVisible(file.id) else { return false }
            guard !text.isEmpty else { return true }
            if text.hasPrefix("#") || text.hasPrefix("＃") {
                let tag = ComicSearchQuery.normalizedTag(String(text.dropFirst()))
                return !tag.isEmpty && file.tags.contains { ComicSearchQuery.normalizedTag($0) == tag }
            }
            let normalized = ComicSearchQuery.normalizedTag(text)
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
        let displayed = visible
        let selected = selection.isEmpty ? [] : files.filter { selection.contains($0.id) && library.isVisible($0.id) && !busy.contains($0.id) }
        let categorySource = CategorySource(files: files.filter { library.isVisible($0.id) },
                                            favorites: library.arrangement.favorites, ready: library.hasScannedFiles)
        return VStack(spacing: 6) {
            HStack(spacing: 18) {
                Button { searchVisible.toggle(); searchFocused = searchVisible } label: { Label("搜索", systemImage: "magnifyingglass") }
                    .accessibilityIdentifier("openLocalPDFSearch")
                Spacer()
                if selecting {
                    Button("完成", action: finishSelection)
                        .accessibilityIdentifier("finishPDFSelection")
                } else {
                    StableControl(key: PDFMenuState(usesThumbnails: usesThumbnails, categorizes: library.arrangement.categorizes)) {
                        Menu {
                            AppButton("选择", systemImage: "checkmark.circle") {
                                searchFocused = false
                                withAnimation(selectionAnimation) { selecting = true }
                            }
                            let categorized = library.arrangement.categorizes
                            AppButton("分类", systemImage: categorized ? "checkmark" : "circle") {
                                updateArrangement { $0.categorizes.toggle() }
                            }
                            .accessibilityValue(categorized ? "已开启" : "已关闭")
                            PreviewModeMenuButton(store: store, usesThumbnails: displaysThumbnails, showsIcon: false)
                                .disabled(library.arrangement.categorizes)
                            Divider()
                            AppButton("排序", systemImage: "arrow.up.arrow.down") { showSortSettings = true }
                        } label: { Label("更多", systemImage: "ellipsis.circle") }
                        .menuOrder(.fixed)
                        .accessibilityIdentifier("localPDFMore")
                    }.equatable()
                }
            }.libraryControlRow().tint(.primary).padding(.horizontal, layout.sideInset)
            if searchVisible {
                LibrarySearchField(prompt: "漫画名、JM 号或 #标签", query: $query,
                                   focused: $searchFocused, fieldID: "localPDFSearch",
                                   submitID: "submitLocalPDFSearch") { searchFocused = false }
                    .padding(.horizontal, layout.sideInset)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    if !library.hasScannedFiles && failure == nil { ProgressView("正在读取 PDF…").padding(32) }
                    else if displayed.isEmpty && (!library.arrangement.categorizes || failure != nil) {
                        AppEmptyView(failure ?? (query.isEmpty ? "这里还没有 PDF" : "没有匹配的 PDF"), systemImage: "doc.richtext",
                            description: Text(query.isEmpty ? "将 PDF 放入软件文件根目录，无需新建文件夹。" : "标签搜索必须以 # 开头；无标签元数据的 PDF 可按漫画名或 JM 号搜索。"))
                    }
                    if library.arrangement.categorizes {
                        if let index = library.categoryIndex {
                            categoryList(index.categories(for: displayed))
                        } else if library.hasScannedFiles {
                            ProgressView("正在整理分类…").padding(32)
                        }
                    } else {
                        let pinned = displayed.filter { library.arrangement.pinned.contains($0.id) }
                        let remaining = displayed.filter { !library.arrangement.pinned.contains($0.id) }
                        if !pinned.isEmpty {
                            Label("置顶", systemImage: "pin").font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            pdfGrid(pinned)
                            if !remaining.isEmpty { Divider().padding(.vertical, 4) }
                        }
                        pdfGrid(remaining)
                    }
                    Text("\(displayed.count) 个 PDF · 根目录").font(.caption).foregroundStyle(.secondary).padding(.vertical)
                }
                .padding(.top, 8)
                .padding(.horizontal, layout.sideInset)
                .padding(.bottom, selecting ? selectionBottomPadding + 60 : 48)
            }.scrollIndicators(.hidden)
                .refreshable { await reload() }
                .libraryScrollEdges()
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
            .modifier(AnchoredDeletionConfirmation(bottomInset: bottomInset, isPresented: Binding(
                get: { deletion != nil }, set: { if !$0 { deletion = nil } }
            ), expandsFromBottomTrailing: deletion?.isBatch == true) {
                if let request = deletion {
                    ComicConfirmationPopover(
                        title: request.isBatch ? "删除所选 PDF？" : "删除源PDF？",
                        message: request.isBatch ? "将删除选中的源 PDF 文件。" : "", tint: .red,
                        identifier: "confirmDeletePDF", destructive: true, singleLine: !request.isBatch,
                        confirmationLabel: request.isBatch ? "删除 \(request.files.count) 个项目" : "确认"
                    ) {
                        withAnimation(.easeOut(duration: 0.16)) { deletion = nil }
                        delete(request.files)
                    }
                }
            })
            .task(id: isActive) { if isActive { await reload() } }
            .onChangeCompat(of: isActive) { _, active in if !active { finishSelection(); deletion = nil } }
            .sheet(isPresented: $showSortSettings) { PDFSortSettings(sort: $sort) }
            .task(id: categorySource) {
                guard categorySource.ready else { return }
                await library.prepareCategories(for: categorySource.files)
            }
            .onChangeCompat(of: scenePhase) { _, phase in if phase == .active { Task { await reload() } } }
            .alert("操作未完成", isPresented: Binding(get: { actionFailure != nil }, set: { if !$0 { actionFailure = nil } })) {
                Button("好", role: .cancel) { actionFailure = nil }
            } message: { Text(actionFailure ?? "") }
            .sheet(item: $sheet) { content in
                Group {
                switch content {
                case .reader(let file):
                NavigationStack {
                    ContinuousPDFReader(url: file.url).navigationTitle(file.title).navigationBarTitleDisplayMode(.inline)
                        .toolbarBackground(.automatic, for: .navigationBar)
                        .toolbarColorScheme(store.preferences.colorScheme, for: .navigationBar)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button { sheet = nil } label: { Text("完成").foregroundStyle(.primary) }.tint(.primary) } }
                }.presentationDragIndicator(.visible)
                case .details(let file): PDFCoverDetails(file: file)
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
                let expanded = expandedCategories.contains(group.id)
                let animating = categoryInTransition == group.id && !reduceMotion
                let animatedCards = group.files.prefix(9)
                let remainingCards = group.files.dropFirst(animatedCards.count)
                VStack(spacing: 0) {
                    Button {
                        toggleCategory(group.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: group.id == "favorites" ? "star" : "folder").frame(width: 24)
                            Text(group.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(group.files.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(categoryInTransition == nil)
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    PDFCategoryReveal(progress: expanded ? 1 : 0) {
                        Group {
                            if group.files.isEmpty {
                                Text("暂无收藏").font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
                            } else {
                                pdfGrid(animatedCards)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .clipped()
                    .allowsHitTesting(expanded && !animating)
                    .accessibilityHidden(!expanded)
                    if expanded && !animating && !remainingCards.isEmpty {
                        pdfGrid(remainingCards)
                            .padding(.top, 10)
                            .transition(.identity)
                    }
                }
            }
        }
    }

    private func toggleCategory(_ id: String) {
        guard categoryInTransition == nil else { return }
        categoryInTransition = id
        let animation = reduceMotion ? nil : Animation.easeInOut(duration: 0.24)
        withAnimation(animation) {
            if expandedCategories.contains(id) { expandedCategories.remove(id) }
            else { expandedCategories.insert(id) }
        }
        // Keep the remainder out of the reveal layout while the first rows animate.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            categoryInTransition = nil
        }
    }

    private func updateArrangement(_ update: (inout PDFShelfArrangement) -> Void) {
        do { try library.updateArrangement(update) }
        catch { actionFailure = error.localizedDescription }
    }

    private var selectionEdgeBackdrop: some View {
        let edgeColor: Color = colorScheme == .dark ? .black : Color(uiColor: .systemBackground)
        return ZStack {
            Rectangle().fill(.ultraThinMaterial)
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
                selectionControls(selected)
            }
        } else {
            selectionControls(selected)
        }
        #else
        selectionControls(selected)
        #endif
    }

    @ViewBuilder private func selectionControls(_ selected: [LocalPDF]) -> some View {
        if selecting {
            selectionBar(selected)
                .transition(reduceMotion ? .opacity :
                    .scale(scale: 0.7, anchor: .bottom).combined(with: .offset(y: 12)).combined(with: .opacity))
        }
    }

    private func selectionBar(_ selected: [LocalPDF]) -> some View {
        HStack(spacing: 12) {
            if selected.isEmpty {
                Button {} label: { selectionIcon("square.and.arrow.up", id: "share", enabled: false) }
                    .disabled(true)
                    .accessibilityLabel("分享")
            } else {
                ShareLink(items: selected.map { SharedPDF(url: $0.url) }, preview: { pdf in
                    SharePreview(pdf.url.deletingPathExtension().lastPathComponent)
                }) {
                    selectionIcon("square.and.arrow.up", id: "share", enabled: true)
                }
                .accessibilityLabel("分享")
                .accessibilityIdentifier("shareSelectedPDFs")
            }
            Text(selected.isEmpty ? "选择项目" : "已选择 \(selected.count) 部漫画")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .shadow(color: Color(uiColor: .systemBackground).opacity(0.9), radius: 3)
                .allowsHitTesting(false)
                .accessibilityIdentifier("pdfSelectionCount")
            Button(role: .destructive) {
                deletion = PDFDeletionRequest(files: selected, isBatch: true)
            } label: {
                selectionIcon("trash", id: "delete", enabled: !selected.isEmpty)
            }
            .disabled(selected.isEmpty)
            .accessibilityLabel("删除所选 PDF")
            .accessibilityIdentifier("deleteSelectedPDFs")
            .deletionConfirmationAnchor(deletion?.isBatch == true)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, layout.sideInset + 8)
    }

    @ViewBuilder private func selectionIcon(_ symbol: String, id: String, enabled: Bool) -> some View {
        let icon = Image(systemName: symbol)
            .font(.title3.weight(.medium))
            .foregroundStyle(Color.primary.opacity(enabled ? 1 : 0.35))
            .frame(width: 46, height: 46)
            .contentShape(Circle())
        #if compiler(>=6.2)
        if #available(iOS 26, *), !AppAppearance.forceTraditional {
            icon.glassEffect(.regular.interactive(enabled), in: Circle())
                .glassEffectID(id, in: selectionGlass)
                .glassEffectTransition(reduceMotion ? .identity : .materialize)
        } else {
            icon.background(.regularMaterial, in: Circle())
        }
        #else
        icon.background(.regularMaterial, in: Circle())
        #endif
    }

    private func finishSelection() {
        withAnimation(selectionAnimation) {
            selecting = false
            selection.removeAll()
        }
    }

    private var selectionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.85)
    }

    private func pdfRow(_ file: LocalPDF) -> some View {
        let selected = selection.contains(file.id)
        return Button {
            if selecting {
                if selected { selection.remove(file.id) }
                else { selection.insert(file.id) }
            } else {
                sheet = .reader(file)
            }
        } label: {
            if displaysThumbnails {
                ComicThumbnailFace(cardWidth: layout.thumbnailCardWidth) {
                    PDFPageImage(url: file.url, index: 0, width: 360)
                }
                .overlay(alignment: .bottomTrailing) {
                    if selecting { selectionMark(selected).padding(11) }
                }
            } else {
            HStack(spacing: 12) {
                PDFPageImage(url: file.url, index: 0, width: 160).frame(width: 48, height: 68).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    Text(file.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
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
            .accessibilityValue(selecting ? (selected ? "已选择" : "未选择") : (library.isDisliked(file.id) ? "不喜欢" : ""))
            .accessibilityAddTraits(selecting && selected ? .isSelected : [])
            .disabled(busy.contains(file.id))
            .contextMenu {
                if !selecting { pdfCardMenu(file) }
            }
            .deletionConfirmationAnchor(deletion?.isBatch == false && deletion?.files.first?.id == file.id)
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
        if library.arrangement.categorizes {
            let favorite = library.arrangement.favorites.contains(file.comicKey)
            Button {
                updateArrangement {
                    if favorite { $0.favorites.remove(file.comicKey) }
                    else { $0.favorites.insert(file.comicKey) }
                }
            } label: { Label(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "star.slash" : "star") }
        } else {
            let pinned = library.arrangement.pinned.contains(file.id)
            Button {
                updateArrangement {
                    if pinned { $0.pinned.remove(file.id) }
                    else { $0.pinned.insert(file.id) }
                }
            } label: { Label(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin") }
        }
        ShareLink(item: SharedPDF(url: file.url), preview: SharePreview(file.title)) {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        Button { sheet = .details(file) } label: { Label("详细信息", systemImage: "info.circle") }
        AppButton("查看作者信息", systemImage: "person.crop.circle") {
            onAuthor(file.platform.flatMap { platform in
                file.comicID.isEmpty ? nil : Comic(id: file.comicID, title: file.title, platform: platform)
            })
        }
        Button { toggleDislike(file) } label: {
            Label(library.isDisliked(file.id) ? "取消不喜欢" : "不喜欢该漫画",
                  systemImage: library.isDisliked(file.id) ? "arrow.uturn.backward" : "hand.thumbsdown")
        }
        Button(role: .destructive) { deletion = PDFDeletionRequest(files: [file]) } label: {
            Label("删除源文件", systemImage: "trash")
        }
    }
    private func toggleDislike(_ file: LocalPDF) {
        if library.isDisliked(file.id) {
            do { try library.restore(file.id) } catch { actionFailure = error.localizedDescription }
        } else {
            busy.insert(file.id)
            Task { @MainActor in
                defer { busy.remove(file.id) }
                do { try await dislike(file) } catch { actionFailure = error.localizedDescription }
            }
        }
    }
    private func dislike(_ file: LocalPDF) async throws {
        try library.dislike(file, cover: await cover(file))
    }
    private func cover(_ file: LocalPDF) async -> Data? {
        let image = try? await LocalPDFLoader.image(url: file.url, page: 0, width: 180)
        return image.flatMap { UIImage(cgImage: $0).pngData() }
    }
    private func delete(_ requested: [LocalPDF]) {
        let present = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) })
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
                    try library.deleteSource(file)
                    removed.insert(file.id)
                } catch {
                    failures.append(file.title + " · " + error.localizedDescription)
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
                actionFailure = failures.count == 1 ? first : "有 \(failures.count) 个 PDF 未能删除。\n" + first
            }
        }
    }
    @MainActor private func reload() async {
        guard !loading else { return }
        loading = true; failure = nil
        defer { loading = false }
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

private struct PDFCategoryReveal: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard progress > 0, let content = subviews.first else {
            return CGSize(width: proposal.width ?? 0, height: 0)
        }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: size.height * min(progress, 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.height > 0, let content = subviews.first else { return }
        content.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                      proposal: ProposedViewSize(width: bounds.width, height: nil))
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
                        PDFPageImage(url: file.url, index: 0, width: 900)
                            .frame(maxWidth: .infinity)
                            .frame(height: AppLayout(width: geometry.size.width, height: geometry.size.height).previewHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                        Text(file.title).font(.title2.bold())
                        Text(file.reference).foregroundStyle(.secondary)
                        if !file.tags.isEmpty { Text(file.tags.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
                        Text(file.url.lastPathComponent).font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                            Spacer()
                            Text(file.date, style: .date)
                        }.font(.footnote).foregroundStyle(.secondary)
                    }.padding().frame(maxWidth: 600).frame(maxWidth: .infinity)
                }
            }.navigationTitle("封面详情").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Text("完成").foregroundStyle(.primary) }.tint(.primary) } }
        }
    }
}

struct PDFExclusionsSection: View {
    @ObservedObject var library: LocalPDFLibraryState
    @State private var failure: String?
    var body: some View {
        Section {
            ForEach(library.exclusions) { record in
                HStack(spacing: 12) {
                    Group {
                        if let data = record.cover, let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFit() }
                        else { Image(systemName: "doc.richtext").foregroundStyle(.secondary) }
                    }.frame(width: 48, height: 68).clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.title).font(.subheadline.weight(.medium))
                        HStack {
                            Text(record.reference).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "hand.thumbsdown").foregroundStyle(.primary).accessibilityLabel("不喜欢")
                            Button("取消排除") {
                                do { try library.restore(record.id) } catch { failure = error.localizedDescription }
                            }.font(.caption).buttonStyle(.borderless).accessibilityIdentifier("restorePDF-" + record.id)
                        }
                    }
                }.padding(.vertical, 4)
            }
        } header: { Text("PDF 预览 · 不喜欢 · \(library.exclusions.count)") } footer: {
            Text("PDF 名单保存在本机。取消排除后，仍存在的源 PDF 会重新显示；已删除的源文件不会恢复。")
        }
        .alert("操作未完成", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

private struct ContinuousPDFReader: View {
    let url: URL
    @State private var ratios: [CGFloat] = []
    @State private var failure: String?
    var body: some View {
        GeometryReader { geometry in
            Group {
                if let failure {
                    AppEmptyView(failure, systemImage: "doc.richtext")
                } else if ratios.isEmpty {
                    ProgressView("正在读取 PDF…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(ratios.indices, id: \.self) { index in
                                PDFPageImage(url: url, index: index, width: 1200)
                                    // The placeholder and rendered page share exactly the same
                                    // height, including when an offscreen bitmap is released.
                                    .frame(width: geometry.size.width, height: geometry.size.width * ratios[index])
                                    .background(Color.white)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("漫画页面")
                                    .accessibilityIdentifier("pdfReaderPage-\(index)")
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .pdfReaderTopFade()
                    .accessibilityIdentifier("pdfContinuousReader")
                }
            }
        }.background(.background)
            .task(id: url) {
                do {
                    let pages = try await PDFPageLayout.aspectRatios(url: url)
                    try Task.checkCancellation()
                    ratios = pages
                }
                catch is CancellationError { }
                catch { failure = error.localizedDescription }
            }
    }
}

private struct PDFPageImage: View {
    let url: URL
    let index: Int
    let width: Int
    @State private var image: CGImage?
    @State private var failure: String?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().comicImageBrightness() }
            else if let failure { Text(failure).font(.caption).foregroundStyle(.secondary).padding() }
            else { ProgressView().frame(maxWidth: .infinity, minHeight: 64) }
        }.task(id: url.path + ":\(index):\(width)") {
            do {
                let rendered = try await LocalPDFLoader.image(url: url, page: index, width: width)
                try Task.checkCancellation()
                image = rendered
            } catch is CancellationError { } catch { failure = error.localizedDescription }
        }.onDisappear { image = nil }
    }
}
