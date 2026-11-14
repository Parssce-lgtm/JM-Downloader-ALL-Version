import SwiftUI
import UIKit
import Combine

enum SelectionMode: Equatable { case none, download, hide }
enum LibraryTab: String, CaseIterable { case preview = "PDF 预览", downloads = "下载任务", favorites = "漫画收藏", recommendations = "漫画推荐" }

struct ContentView: View {
    let store: AppStore
    @ObservedObject var navigation: AppNavigationState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settingsIconColor: Color { colorScheme == .dark ? .white : .black }
    @State private var settings = false
    @State private var logHistory = false
    @State private var showImageOCR = false
    @State private var authorPage: ComicAuthorPage?
    @State private var tab: LibraryTab = .favorites
    @State private var bottomInset: CGFloat = 0
    @State private var pageStates = Dictionary(uniqueKeysWithValues: LibraryTab.allCases.map { ($0, LibraryPageState()) })
    var body: some View {
        NavigationStack {
            ZStack {
                libraryWorkspace
                    .blur(radius: showImageOCR && !reduceMotion ? 14 : 0)
                    .opacity(showImageOCR ? 0 : 1)
                    .allowsHitTesting(!showImageOCR)
                    .accessibilityHidden(showImageOCR)

                Text("开发中")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: !showImageOCR && !reduceMotion ? 14 : 0)
                    .opacity(showImageOCR ? 1 : 0)
                    .accessibilityHidden(!showImageOCR)
                    .accessibilityIdentifier("imageOCRDevelopmentStatus")
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .accessibilityAction(.escape) {
                if showImageOCR { setImageOCR(false) }
            }
            .navigationTitle(showImageOCR ? "image OCR" : "JM downloader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { workspaceTitle }
                ToolbarItem(placement: .navigationBarTrailing) {
                    settingsButton { settings = true }
                }
            }
            .sheet(isPresented: $settings) { SettingsView(store: store) }
            .navigationDestination(isPresented: $logHistory) { LogHistoryView(store: store) }
            .navigationDestination(isPresented: Binding(get: { authorPage != nil }, set: { if !$0 { authorPage = nil } })) {
                if let authorPage { ComicAuthorView(store: store, comic: authorPage.comic) }
            }
            .onChangeCompat(of: store.account) { _, _ in resetPages() }
            .onChangeCompat(of: store.platform) { _, _ in resetPages() }
            .alert("提示", isPresented: Binding(get: { store.alert != nil && !settings }, set: { if !$0 && !settings { store.alert = nil } })) {
                Button("好") { store.alert = nil }
            } message: { Text(store.alert ?? "") }
        }.scrollDismissesKeyboard(.interactively)
            .background(WindowBottomInsetReader(inset: $bottomInset))
    }

    private var libraryWorkspace: some View {
        GeometryReader { geometry in
        let layout = AppLayout(width: geometry.size.width, height: geometry.size.height)
        VStack(spacing: 10) {
            Picker("浏览类型", selection: $tab) {
                ForEach(LibraryTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("libraryTabs")
                .padding(.horizontal, layout.sideInset)
            TabView(selection: $tab) {
                ForEach(LibraryTab.allCases, id: \.self) { item in
                    Group {
                        if item == .preview {
                            PDFLibraryView(store: store, isActive: tab == .preview,
                                           usesThumbnails: navigation.configuration.preferences.thumbnailPreviewEnabled == true,
                                           bottomInset: bottomInset,
                                           onAuthor: { authorPage = ComicAuthorPage(comic: $0) })
                        } else {
                            LibraryModuleView(store: store, pageState: pageStates[item]!, tab: item, isActive: item == tab,
                                              bottomInset: bottomInset, onSettings: { settings = true },
                                              onAuthor: { authorPage = ComicAuthorPage(comic: $0) })
                        }
                    }.tint(store.preferences.accent).environment(\.appLayout, layout)
                        .tag(item).accessibilityHidden(item != tab)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea(.container, edges: .bottom)
                .accessibilityIdentifier("libraryPager")
        }.frame(maxWidth: layout.contentWidth).frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .overlay(alignment: .bottom) {
                FloatingLibraryNotice(store: store, favorites: pageStates[.favorites]!, recommendations: pageStates[.recommendations]!, tab: tab, onLogs: { logHistory = true })
                    .padding(.horizontal, layout.noticeInset(bottomSafeArea: bottomInset))
                    .frame(maxWidth: layout.contentWidth)
                    .padding(.bottom, layout.noticeInset(bottomSafeArea: bottomInset))
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private var workspaceTitle: some View {
        ZStack {
            Button("JM downloader") { setImageOCR(true) }
                .contextMenu {
                    if tab != .preview {
                        AppButton("返回顶部", systemImage: "arrow.up.to.line", action: scrollToTop)
                            .accessibilityIdentifier("scrollToTop")
                    }
                }
                .accessibilityIdentifier("openImageOCR")
                .accessibilityHint("进入 image OCR")
                .blur(radius: showImageOCR && !reduceMotion ? 8 : 0)
                .opacity(showImageOCR ? 0 : 1)
                .allowsHitTesting(!showImageOCR)
                .accessibilityHidden(showImageOCR)

            Button("image OCR") { setImageOCR(false) }
                .accessibilityIdentifier("closeImageOCR")
                .accessibilityHint("返回 JM downloader")
                .blur(radius: !showImageOCR && !reduceMotion ? 8 : 0)
                .opacity(showImageOCR ? 1 : 0)
                .allowsHitTesting(showImageOCR)
                .accessibilityHidden(!showImageOCR)
        }
        .font(.headline).foregroundStyle(.primary).buttonStyle(.plain)
    }

    private func setImageOCR(_ visible: Bool) {
        if visible {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(.easeInOut(duration: reduceMotion ? 0.15 : 0.28)) {
            showImageOCR = visible
        }
    }
    private func scrollToTop() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        pageStates[tab]?.scrollToTopRequest += 1
    }

    private func settingsButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .symbolRenderingMode(.monochrome)
                .fontWeight(.semibold)
                .foregroundStyle(settingsIconColor)
        }
        .tint(settingsIconColor)
        .accessibilityLabel("设置")
        .accessibilityIdentifier("settings")
    }
    private func resetPages() {
        pageStates = Dictionary(uniqueKeysWithValues: LibraryTab.allCases.map { ($0, LibraryPageState()) })
    }
}

private struct ComicAuthorPage {
    let comic: Comic?
}

// GeometryReader's safe area includes the keyboard. Floating notices need the
// window's home-indicator inset so they stay below the search controls.
private struct WindowBottomInsetReader: UIViewRepresentable {
    @Binding var inset: CGFloat
    final class HostView: UIView {
        var report: ((CGFloat) -> Void)?
        private var lastInset: CGFloat?
        override func didMoveToWindow() { super.didMoveToWindow(); updateInset() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); updateInset() }
        override func layoutSubviews() { super.layoutSubviews(); updateInset() }
        private func updateInset() {
            guard let window else { return }
            let value = window.safeAreaInsets.bottom
            guard lastInset != value else { return }
            lastInset = value
            DispatchQueue.main.async { [weak self] in self?.report?(value) }
        }
    }
    func makeUIView(context: Context) -> HostView {
        let view = HostView(); view.isUserInteractionEnabled = false
        view.report = { inset = $0 }
        return view
    }
    func updateUIView(_ view: HostView, context: Context) { view.report = { inset = $0 } }
}

@MainActor
private final class LibraryPageState: ObservableObject {
    let comicFilter = LibraryComicFilterCache()
    @Published var folder: String = "全部收藏夹"
    @Published var query: String = ""
    @Published var submittedQuery: String = ""
    @Published var showSearch: Bool = false
    @Published var globalSearch: Bool = false
    @Published var favoriteVisibility: FavoriteVisibility = .regular
    @Published var showDownloadedRecommendations: Bool = false
    @Published var mode: SelectionMode = .none
    @Published var selected: Set<String> = []
    @Published var deleteAnchor: String? = nil
    @Published var deleteIDs: Set<String> = []
    @Published var scrollToTopRequest = 0
}

private struct LibraryModuleView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var pageState: LibraryPageState
    let tab: LibraryTab
    let isActive: Bool
    let bottomInset: CGFloat
    let onSettings: () -> Void
    let onAuthor: (Comic) -> Void
    private var folder: String {
        get { pageState.folder }
        nonmutating set { pageState.folder = newValue }
    }
    private var query: String {
        get { pageState.query }
        nonmutating set { pageState.query = newValue }
    }
    private var submittedQuery: String {
        get { pageState.submittedQuery }
        nonmutating set { pageState.submittedQuery = newValue }
    }
    private var showSearch: Bool {
        get { pageState.showSearch }
        nonmutating set { pageState.showSearch = newValue }
    }
    private var globalSearch: Bool {
        get { pageState.globalSearch }
        nonmutating set { pageState.globalSearch = newValue }
    }
    private var showDownloadedFavorites: Bool {
        get { pageState.favoriteVisibility == .downloaded }
        nonmutating set { pageState.favoriteVisibility = newValue ? .downloaded : .regular }
    }
    private var showHiddenFavorites: Bool {
        get { pageState.favoriteVisibility == .hidden }
        nonmutating set { pageState.favoriteVisibility = newValue ? .hidden : .regular }
    }
    private var showDownloadedRecommendations: Bool {
        get { pageState.showDownloadedRecommendations }
        nonmutating set { pageState.showDownloadedRecommendations = newValue }
    }
    private var mode: SelectionMode {
        get { pageState.mode }
        nonmutating set { pageState.mode = newValue }
    }
    private var selected: Set<String> {
        get { pageState.selected }
        nonmutating set { pageState.selected = newValue }
    }
    private var deleteAnchor: String? {
        get { pageState.deleteAnchor }
        nonmutating set { pageState.deleteAnchor = newValue }
    }
    private var deleteIDs: Set<String> {
        get { pageState.deleteIDs }
        nonmutating set { pageState.deleteIDs = newValue }
    }
    @State private var previewComic: Comic?
    @State private var onlineComic: Comic?
    @State private var downloadAnchor: String?
    @State private var pendingDownloads: [Comic] = []
    @State private var pendingResume: UUID?
    @Environment(\.appLayout) private var layout
    @FocusState private var searchFocused: Bool

    private var searchScope: ComicSearchScope { tab == .favorites ? .favorites : .recommendations }
    private var searchState: ComicSearchState { store.searchState(searchScope) }
    private var source: [Comic] { globalSearch ? searchState.results : (tab == .favorites ? store.favorites : store.recommendations) }
    private var comics: [Comic] {
        pageState.comicFilter.value(for: LibraryComicFilter(
            comics: source, recommendations: tab == .recommendations, isSearch: globalSearch,
            downloaded: store.downloadedComicKeys,
            excluded: Set(store.excluded.map(DownloadCatalog.key)),
            pendingDislikes: Set(store.pendingDislikedComics.map(DownloadCatalog.key)),
            hidden: store.libraries[store.account]?.hiddenComicKeys ?? [],
            tagBlacklist: store.tagBlacklist, titleBlacklist: store.titleBlacklist,
            visibility: pageState.favoriteVisibility,
            showDownloaded: showDownloadedRecommendations, folder: folder,
            hideDownloadedInThumbnails: store.preferences.thumbnailPreviewEnabled == true))
    }
    private var selectionItems: [Comic] { tab == .downloads ? tasks.map(\.comic) : comics }
    private var catalog: [Comic] {
        var seen = Set<String>()
        return (source + store.visibleJobs.map(\.comic)).filter { seen.insert($0.id).inserted }
    }
    private var tasks: [DownloadJob] {
        store.visibleJobs.filter { query.isEmpty || globalSearch || $0.comic.title.localizedCaseInsensitiveContains(query) || $0.comic.id.contains(query) }
    }
    private var busy: Bool { store.signingIn || (globalSearch ? searchState.searching : (tab == .favorites ? store.refreshing : (store.recommending || store.refreshing))) }
    private var failed: Bool {
        !store.connected || (globalSearch ? searchState.failure != nil : (tab == .favorites ? store.favoriteFailure != nil : (store.recommendationFailure != nil || store.favoriteFailure != nil)))
    }
    private var failureKind: LibraryFailureKind {
        if !store.connected { return .load }
        return (globalSearch ? searchState.failureKind : (tab == .favorites ? store.favoriteFailureKind : (store.recommendationFailureKind ?? store.favoriteFailureKind))) ?? .load
    }

    var body: some View {
        VStack(spacing: 6) {
            if tab == .downloads { queueControls.tint(.primary).foregroundStyle(.primary).padding(.horizontal, layout.sideInset) }
            else {
                toolsPane.frame(minHeight: comics.isEmpty ? AppLayout.statusHeaderHeight : nil, alignment: .top)
                    .tint(.primary).foregroundStyle(.primary).padding(.horizontal, layout.sideInset)
            }
            if tab == .downloads { queuePane }
            else { libraryPane }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(AnchoredDeletionConfirmation(bottomInset: bottomInset, isPresented: Binding(
                get: { deleteAnchor != nil }, set: { if !$0 { deleteAnchor = nil; deleteIDs = [] } }
            )) { deletionContent })
            .scrollDismissesKeyboard(.interactively)
            .accessibilityHidden(!isActive)
            .sheet(item: $previewComic) { CoverPreview(comic: $0, preferences: store.preferences) }
            .sheet(item: $onlineComic) { OnlineComicReader(store: store, comic: $0) }
            .onChangeCompat(of: isActive) { _, active in if !active { dismissTransientControls() } }
            .onChangeCompat(of: store.platform) { _, _ in resetPage() }
            .onChangeCompat(of: store.account) { _, _ in resetPage() }
    }
    private func resetPage() { showDownloadedFavorites = false; showDownloadedRecommendations = false; showHiddenFavorites = false; endSelection(); folder = "全部收藏夹"; exitSearch() }
    private func dismissTransientControls() {
        // A native page transition already animates. Do not start a second spring
        // or publish unchanged selection values every time a page becomes inactive.
        guard showSearch || searchFocused || mode != .none || !selected.isEmpty else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if showSearch { showSearch = false }
            if searchFocused { searchFocused = false }
            if mode != .none { mode = .none }
            if !selected.isEmpty { selected = [] }
        }
    }
    private func refreshCurrentList() {
        if globalSearch { store.search(submittedQuery, scope: searchScope) }
        else if tab == .favorites { store.refreshFavorites() }
        else { store.loadRecommendations() }
    }
    private func exitSearch() {
        if globalSearch { store.cancelSearch(scope: searchScope) }
        globalSearch = false; showSearch = false; searchFocused = false; query = ""; submittedQuery = ""
    }
    private var toolsPane: some View {
        VStack(spacing: 8) {
            controls
            if showSearch {
                LibrarySearchField(prompt: "漫画名、#标签或标签A+标签B", query: $pageState.query,
                                   focused: $searchFocused, fieldID: "comicSearchField",
                                   submitID: "submitComicSearch", submit: submitSearch)
                    .task { searchFocused = true }
            }
            if globalSearch {
                HStack {
                    Text("搜索：" + submittedQuery).lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    Button(tab == .recommendations ? "返回推荐" : "返回收藏") { exitSearch() }
                        .buttonStyle(.plain).foregroundStyle(.primary)
                        .fixedSize().contentShape(Rectangle())
                        .accessibilityIdentifier("exitComicSearch")
                }.font(.caption)
            }
            if mode != .none { selectionBar }
        }
    }
    private var libraryPane: some View {
        let displayed = comics
        let downloaded = store.downloadedComicKeys
        let accountJobs = Dictionary(store.jobs.lazy.filter { $0.owner == store.account }.map {
            (DownloadCatalog.key($0.comic), $0)
        }, uniquingKeysWith: { $0.state.sortPriority <= $1.state.sortPriority ? $0 : $1 })
        return VStack(spacing: 0) {
            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 9) {
                    Color.clear.frame(height: 0).id("libraryTop")
                    if displayed.isEmpty {
                        emptyLibrary
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: store.preferences.thumbnailPreviewEnabled == true ? 3 : 1), spacing: 9) {
                        ForEach(displayed) { comic in
                            let key = DownloadCatalog.key(comic)
                            if store.preferences.thumbnailPreviewEnabled == true {
                                thumbnailCard(comic, job: accountJobs[key], isDownloaded: downloaded.contains(key))
                            } else {
                                comicRow(comic, isDownloaded: downloaded.contains(key), isRunning: accountJobs[key]?.state.isRunning == true)
                            }
                        }
                    }
                    if globalSearch && searchState.page > 0 && (searchState.hasMore || searchState.failure != nil) {
                        let next = searchState.page + 1
                        if searchState.searching {
                            ProgressView().padding(.vertical, 8)
                        } else {
                            Button(searchState.failure == nil ? "加载更多" : "重试加载更多") {
                                store.search(submittedQuery, page: next, scope: searchScope)
                            }
                            .task(id: next) {
                                guard isActive, !searchState.searching, searchState.failure == nil, searchState.consecutiveEmptyBatches < 3 else { return }
                                store.search(submittedQuery, page: next, scope: searchScope)
                            }
                        }
                    }
                }.padding(.bottom, 100 + bottomInset)
            }
            .accessibilityIdentifier("libraryScroll-" + tab.rawValue)
            .scrollIndicators(.hidden)
            .libraryScrollEdges()
            .onChangeCompat(of: pageState.scrollToTopRequest) { _, _ in
                withAnimation(.appTransition) { reader.scrollTo("libraryTop", anchor: .top) }
            }
            .refreshable {
                refreshCurrentList()
            }
            }
        }.padding(.horizontal, layout.sideInset).padding(.top, 8)
    }
    private var menuState: LibraryMenuState {
        LibraryMenuState(pageOwner: ObjectIdentifier(pageState), page: tab, mode: mode, visibility: pageState.favoriteVisibility,
                         showDownloadedRecommendations: showDownloadedRecommendations,
                         hasSelection: !selected.isEmpty, deletionAnchor: deleteAnchor, deletionIDs: deleteIDs,
                         usesThumbnails: store.preferences.thumbnailPreviewEnabled == true)
    }
    private var controls: some View {
        HStack(spacing: 18) {
            if tab == .recommendations {
                searchButton
            } else {
                searchButton
                let folders = Array(Set(store.favorites.flatMap(\.folders))).sorted()
                StableControl(key: FolderMenuState(pageOwner: ObjectIdentifier(pageState), selected: folder, folders: folders)) {
                    Menu {
                        Button("全部收藏夹") { exitSearch(); folder = "全部收藏夹" }
                        ForEach(folders, id: \.self) { item in
                            Button(item) { exitSearch(); folder = item }
                        }
                    } label: { Label(folder == "全部收藏夹" ? "收藏夹" : folder, systemImage: "folder").lineLimit(1) }
                }.equatable()
            }
            Spacer(minLength: 0)
            StableControl(key: menuState) {
                Menu {
                    AppButton("选择漫画", systemImage: "checkmark.circle") { beginSelection(.download) }
                    if tab == .favorites {
                        AppButton(mode == .hide ? "关闭隐藏漫画" : "选择隐藏漫画", systemImage: mode == .hide ? "xmark.circle" : "eye.slash") {
                            if mode == .hide { endSelection() } else { beginSelection(.hide) }
                        }
                        Divider()
                        AppButton("刷新当前列表", systemImage: "arrow.clockwise") { refreshCurrentList() }
                        AppButton(showDownloadedFavorites ? "隐藏已下载" : "查看已下载", systemImage: "checkmark.circle") {
                            showDownloadedFavorites.toggle(); endSelection()
                        }
                        AppButton(showHiddenFavorites ? "收起隐藏漫画" : "查看隐藏漫画", systemImage: "eye") {
                            showHiddenFavorites.toggle(); endSelection()
                        }
                    } else {
                        AppButton("刷新列表", systemImage: "arrow.clockwise") { refreshCurrentList() }
                        Divider()
                        if store.preferences.thumbnailPreviewEnabled != true {
                            AppButton(showDownloadedRecommendations ? "隐藏已下载" : "查看已下载", systemImage: "checkmark.circle") {
                                showDownloadedRecommendations.toggle(); endSelection()
                            }
                        }
                    }
                    Divider()
                    PreviewModeMenuButton(store: store, usesThumbnails: store.preferences.thumbnailPreviewEnabled == true)
                } label: { Label("更多", systemImage: "ellipsis.circle") }
                    .menuOrder(.fixed)
                    .accessibilityIdentifier("libraryMore-" + tab.rawValue)
            }.equatable()

        }.libraryControlRow()
    }
    private var selectionBar: some View {
        HStack {
            Button(selected.count == selectionItems.count && !selectionItems.isEmpty ? "取消全选" : "全选") {
                if selected == Set(selectionItems.map(\.id)) { selected = [] } else { selected = Set(selectionItems.map(\.id)) }
            }
            Text("已选 \(selected.count)").foregroundStyle(.secondary)
            Spacer()
            Button(mode == .hide ? "隐藏漫画" : "下载") {
                let items = catalog.filter { selected.contains($0.id) }
                if mode == .hide { store.hideFavorites(items); endSelection() }
                else { requestDownload(items, anchor: "selection"); if downloadAnchor == nil { endSelection() } }
            }.disabled(selected.isEmpty)
            Button("取消") { endSelection() }
        }.font(.caption.weight(.medium))
            .popover(isPresented: downloadBinding("selection"), attachmentAnchor: .rect(.bounds), arrowEdge: nil) { cardActionContent }
    }
    private var emptyLibrary: some View {
        let state: LibraryStatusIcon.Status
        let title: String
        let identifier: String
        if busy {
            let loadingFavorites = tab == .favorites && !globalSearch
            state = loadingFavorites ? .loading : .searching
            title = loadingFavorites ? "正在加载" : "正在搜索…"
            identifier = "librarySearching"
        } else if failed {
            let disconnected = failureKind == .network
            state = disconnected ? .disconnected : .failed
            title = disconnected ? "网络已断开" : "加载失败"
            identifier = disconnected ? "libraryDisconnected" : "libraryFailed"
        } else {
            state = .empty
            title = "这里还没有漫画"
            identifier = "libraryEmpty"
        }
        return LibraryStatusMessage(state: state, title: title, identifier: identifier) {
            if !busy && failed && !store.connected {
                Button("前往账号设置") { onSettings() }.buttonStyle(.bordered)
            } else if !busy && !failed {
                Text(globalSearch ? "试试其他漫画名、编号或标签" : (tab == .recommendations && store.favorites.isEmpty ? "收藏漫画后，会根据收藏标签推荐" : "已下载漫画默认收起，可在更多中查看"))
            }
        }
    }
    private func thumbnailCard(_ comic: Comic, job: DownloadJob?, isDownloaded: Bool) -> some View {
        let anchor = "library:" + DownloadCatalog.key(comic)
        let canDownload = !isDownloaded && job?.state.isRunning != true
        return ZStack(alignment: .topTrailing) {
            Button { if mode != .none { toggle(comic.id) } else { previewComic = comic } } label: {
                ComicThumbnailFace(cardWidth: layout.thumbnailCardWidth) {
                    CoverView(comic: comic, preferences: store.preferences)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(comic.title)
            .contextMenu {
                if mode == .none && canDownload {
                    AppButton("下载漫画", systemImage: "arrow.down") {
                        requestDownload([comic], anchor: anchor)
                    }.disabled(store.scanningDownloads)
                }
                comicMenu(comic, anchor: anchor)
            }

            // The menu lifts the face for its preview. Keep live job controls
            // outside that view so updates remain visible as the menu closes.
            if mode != .none {
                checkmark(comic.id).padding(12).allowsHitTesting(false)
            } else if let job, !isDownloaded, job.state.isRunning || job.state == .paused || job.state == .failed {
                ThumbnailProgressButton(job: job, tint: store.preferences.accent) {
                    if job.state.isRunning { store.engine.pause(job.id) }
                    else { requestDownload([comic], anchor: anchor, resume: job.id) }
                }.padding(3)
            }
        }
            .opacity(tab == .recommendations && store.isPendingDislike(comic) ? 0.45 : 1)
            .accessibilityElement(children: .contain).accessibilityIdentifier("comicCard-" + comic.id)
            .popover(isPresented: downloadBinding(anchor), attachmentAnchor: .rect(.bounds), arrowEdge: nil) { cardActionContent }
    }
    private func comicRow(_ comic: Comic, isDownloaded: Bool, isRunning: Bool) -> some View {
        HStack(spacing: 10) {
            if mode != .none { checkmark(comic.id) }
            Button { if mode != .none { toggle(comic.id) } else { previewComic = comic } } label: {
                CoverView(comic: comic, preferences: store.preferences).frame(width: 48, height: 68).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).accessibilityLabel("预览封面 " + comic.title)
                .accessibilityIdentifier("cover-" + comic.id)
            VStack(alignment: .leading, spacing: 5) {
                Text(comic.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(comic.reason.isEmpty ? comic.reference : comic.reason).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if mode == .none {
                if isDownloaded {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                        .accessibilityLabel("已下载 \(comic.title)").accessibilityIdentifier("downloaded-" + comic.id)
                } else if isRunning {
                    ProgressView().controlSize(.regular).frame(width: 28, height: 28)
                        .accessibilityLabel("正在下载 " + comic.title).accessibilityIdentifier("downloading-" + comic.id)
                } else {
                    Button { requestDownload([comic], anchor: "library:" + DownloadCatalog.key(comic)) } label: { Image(systemName: "arrow.down.circle.fill").font(.title2) }
                        .accessibilityLabel("下载 \(comic.title)").disabled(store.scanningDownloads)
                }
            }
        }.padding(12).frame(minHeight: 92).modifier(ComicCardStyle())
            .opacity(tab == .recommendations && store.isPendingDislike(comic) ? 0.45 : 1)
            .accessibilityElement(children: .contain).accessibilityIdentifier("comicCard-" + comic.id)
            .accessibilityValue(tab == .recommendations && store.isPendingDislike(comic) ? "已标记不喜欢，刷新后隐藏" : "")
            .contentShape(Rectangle()).appTapAtLocation { location in
                if mode != .none { toggle(comic.id) }
                else if location.x <= layout.cardWidth * 0.8 { previewComic = comic }
            }
            .contextMenu { comicMenu(comic, anchor: "library:" + DownloadCatalog.key(comic)) }
            .popover(isPresented: downloadBinding("library:" + DownloadCatalog.key(comic)), attachmentAnchor: .rect(.bounds), arrowEdge: nil) { cardActionContent }
    }
    private var queueControls: some View {
        VStack(spacing: 6) {
            HStack {
                AppButton("全部开始", systemImage: "play.fill") { store.startAll() }.accessibilityIdentifier("startAll")
                Spacer()
                AppButton("全部暂停", systemImage: "pause.fill") { store.pauseAll() }.accessibilityIdentifier("pauseAll")
                StableControl(key: menuState) {
                    Menu {
                        Button("选择任务") { beginSelection(.download) }
                        Button("删除任务及下载缓存", role: .destructive) {
                            if mode == .none { beginSelection(.download) }
                            else if !selected.isEmpty { deleteIDs = selected; deleteAnchor = "queue" }
                        }.disabled(mode != .none && selected.isEmpty)
                        Divider()
                        PreviewModeMenuButton(store: store, usesThumbnails: store.preferences.thumbnailPreviewEnabled == true)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuOrder(.fixed)
                    .accessibilityLabel("任务操作")
                }.equatable()
                    .deletionConfirmationAnchor(deleteAnchor == "queue")
            }.libraryControlRow()
            HStack {
                Label("漫画下载状态", systemImage: "arrow.down.to.line.compact").font(.headline)
                Spacer()
                Text("\(tasks.count) 个任务").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight: AppLayout.libraryControlRowHeight)
            if mode != .none { selectionBar }
        }
    }
    private var queuePane: some View {
        let displayed = tasks
        return VStack(spacing: 0) {
            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 9) {
                    Color.clear.frame(height: 0).id("queueTop")
                    if displayed.isEmpty {
                        LibraryStatusMessage(state: .queue, title: "下载队列空空的", identifier: "queueEmpty") {
                            Text("选一本漫画开始，进度会显示在这里")
                        }
                    }
                    ForEach(displayed) { job in jobRow(job) }
                }.padding(.top, 8).padding(.horizontal, layout.sideInset).padding(.bottom, 100 + bottomInset)
            }.scrollIndicators(.hidden).libraryScrollEdges()
                .onChangeCompat(of: pageState.scrollToTopRequest) { _, _ in
                    withAnimation(.appTransition) { reader.scrollTo("queueTop", anchor: .top) }
                }
            }
        }
    }
    private func jobRow(_ job: DownloadJob) -> some View {
        HStack(spacing: 10) {
            if mode != .none { checkmark(job.comic.id) }
            Button { if mode != .none { toggle(job.comic.id) } else { previewComic = job.comic } } label: {
                CoverView(comic: job.comic, preferences: store.preferences).frame(width: 48, height: 68).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).accessibilityLabel("预览封面 " + job.comic.title)
                .accessibilityIdentifier("cover-" + job.comic.id)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Text(job.comic.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 0)
                    if mode == .none { taskButton(job) }
                }
                JobProgressBar(value: job.displayProgress, reversed: job.state == .exporting, tint: job.state == .completed ? .green : store.preferences.accent)
                    .accessibilityIdentifier("jobProgress-" + job.comic.id)
                HStack {
                    Text(job.state.label).foregroundStyle(job.state == .failed ? .red : .secondary).accessibilityIdentifier("jobState-" + job.comic.id)
                    Spacer()
                    Text(job.progressLabel).accessibilityIdentifier("jobProgressLabel-" + job.comic.id)
                }.font(.caption2).monospacedDigit()
                if !job.message.isEmpty { Text(job.message).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
            }
        }.padding(12).frame(minHeight: 92).modifier(ComicCardStyle())
            .accessibilityElement(children: .contain).accessibilityIdentifier("jobCard-" + job.comic.id)
            .contentShape(Rectangle()).appTapAtLocation { location in
                if mode != .none { toggle(job.comic.id) }
                else if location.x <= layout.cardWidth * 0.8 { previewComic = job.comic }
            }
            .contextMenu {
                if job.state.isRunning { AppButton("暂停下载", systemImage: "pause") { store.engine.pause(job.id) } }
                comicMenu(job.comic, anchor: "job:" + job.id.uuidString)
                if let output = job.output { ShareLink(item: output) { Label("分享 PDF", systemImage: "square.and.arrow.up") } }
            }
            .deletionConfirmationAnchor(deleteAnchor == "job:" + job.id.uuidString)
            .popover(isPresented: downloadBinding("job:" + job.id.uuidString), attachmentAnchor: .rect(.bounds), arrowEdge: nil) { cardActionContent }
    }
    @ViewBuilder private func taskButton(_ job: DownloadJob) -> some View {
        if job.state == .completed {
            if let output = job.output { ShareLink(item: output) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("分享 PDF") }
        } else if [.paused, .failed, .deleted].contains(job.state) {
            Button { requestDownload([job.comic], anchor: "job:" + job.id.uuidString, resume: job.id) } label: { Image(systemName: "play.circle.fill").font(.title3) }.accessibilityLabel("继续下载").accessibilityIdentifier("resume-" + job.comic.id)
        } else {
            Button { store.engine.pause(job.id) } label: { Image(systemName: "pause.circle").font(.title3) }.accessibilityLabel("暂停下载")
        }
    }
    @ViewBuilder private func comicMenu(_ comic: Comic, anchor: String) -> some View {
        AppButton("详细信息", systemImage: "info.circle") { previewComic = comic }
        AppButton("查看作者信息", systemImage: "person.crop.circle") { onAuthor(comic) }
        if store.preferences.onlinePreviewEnabled == true && (tab == .favorites || tab == .recommendations) {
            AppButton("在线预览", systemImage: "book") { onlineComic = comic }
        }
        if tab == .favorites {
            if store.isHiddenFavorite(comic) {
                AppButton("取消隐藏漫画", systemImage: "eye") { store.showFavorite(comic) }
            } else {
                AppButton("隐藏漫画", systemImage: "eye.slash") { store.hideFavorites([comic]) }
            }
        } else if tab == .recommendations {
            AppButton("不喜欢该漫画", systemImage: "hand.thumbsdown") { store.exclude([comic], disliked: true) }
        } else {
            if store.isAutomaticExcluded(comic) {
                AppButton("取消排除该漫画", systemImage: "arrow.triangle.2.circlepath") { store.restoreAutomatic(comic) }
            } else {
                AppButton("排除该漫画", systemImage: "hand.raised") { store.exclude([comic]) }
            }
            AppButton("删除任务及下载缓存", systemImage: "trash", role: .destructive) {
                deleteIDs = [comic.id]; deleteAnchor = anchor
            }
        }
    }
    private func downloadBinding(_ anchor: String) -> Binding<Bool> {
        Binding(get: { downloadAnchor == anchor }, set: {
            if !$0 {
                if downloadAnchor == anchor { downloadAnchor = nil; pendingDownloads = []; pendingResume = nil }
            }
        })
    }
    private func requestDownload(_ comics: [Comic], anchor: String, resume: UUID? = nil) {
        if comics.contains(where: { store.isAutomaticExcluded($0) }) {
            pendingDownloads = comics; pendingResume = resume; downloadAnchor = anchor
        } else if let resume { store.resumeJob(resume) }
        else { store.enqueue(comics) }
    }
    @ViewBuilder private var cardActionContent: some View {
        if downloadAnchor != nil {
            ComicConfirmationPopover(
                title: pendingDownloads.count == 1 ? "该漫画已被排除，是否下载？" : "包含已排除漫画，是否下载？",
                message: "", tint: store.preferences.accent,
                identifier: "confirmExcludedDownload", singleLine: true) {
                    if let id = pendingResume { store.resumeJob(id, confirmedExcluded: true) }
                    else { store.enqueue(pendingDownloads, confirmedExcluded: true) }
                    downloadAnchor = nil; pendingDownloads = []; pendingResume = nil; endSelection()
            }
        }
    }
    private var deletionContent: some View {
        ComicConfirmationPopover(
            title: "删除任务及缓存？",
            message: "", tint: .red, identifier: "confirmDelete",
            destructive: true, singleLine: true) {
                store.deleteJobs(comicIDs: deleteIDs); deleteAnchor = nil; endSelection()
        }
    }
    private func checkmark(_ id: String) -> some View {
        Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle")
            .font(.title2).foregroundStyle(selected.contains(id) ? store.preferences.accent : Color.secondary)
            .frame(width: 28).transition(.move(edge: .leading).combined(with: .opacity))
            .accessibilityLabel(selected.contains(id) ? "已选择" : "未选择")
    }
    private func toggle(_ id: String) { if !selected.insert(id).inserted { selected.remove(id) } }
    private var searchButton: some View {
        AppButton("搜索", systemImage: "magnifyingglass") {
            showSearch = true; searchFocused = true; endSelection()
        }.accessibilityIdentifier("openComicSearch")
    }
    private func submitSearch() {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        query = value; submittedQuery = value; globalSearch = true; searchFocused = false; showSearch = false
        store.search(value, scope: searchScope)
    }
    private func beginSelection(_ value: SelectionMode) { withAnimation(.appTransition) { mode = value; selected = [] } }
    private func endSelection() {
        guard mode != .none || !selected.isEmpty else { return }
        withAnimation(.appTransition) {
            if mode != .none { mode = .none }
            if !selected.isEmpty { selected = [] }
        }
    }
}

struct ComicConfirmationPopover: View {
    let title: String
    let message: String
    let tint: Color
    let identifier: String
    var destructive = false
    var singleLine = false
    var confirmationLabel = "确认"
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: destructive ? 12 : 22) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .lineLimit(singleLine ? 1 : nil)
                    .minimumScaleFactor(singleLine ? 0.75 : 1)
                if !message.isEmpty { Text(message) }
            }.font(.body).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(role: destructive ? .destructive : nil, action: action) {
                Text(confirmationLabel).font(.body.weight(.medium)).foregroundStyle(tint)
                    .frame(maxWidth: .infinity, minHeight: destructive ? 44 : 50)
                    .background(Color.primary.opacity(0.10), in: Capsule())
                    .contentShape(Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier(identifier)
        }
        .padding(destructive ? 14 : 20)
        .frame(idealWidth: destructive ? (singleLine ? 184 : 264) : nil,
               maxWidth: destructive ? (singleLine ? 184 : 264) : nil)
        .frame(width: destructive ? nil : (singleLine ? 300 : 260))
        .modifier(CompactConfirmationIfNeeded(destructive: destructive))
    }
}

private struct CompactConfirmationIfNeeded: ViewModifier {
    let destructive: Bool

    func body(content: Content) -> some View {
        if destructive { content }
        else { content.appCompactConfirmation() }
    }
}

private struct DeletionAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    func deletionConfirmationAnchor(_ active: Bool) -> some View {
        anchorPreference(key: DeletionAnchorKey.self, value: .bounds) { active ? $0 : nil }
    }
}

struct AnchoredDeletionConfirmation<Panel: View>: ViewModifier {
    let bottomInset: CGFloat
    @Binding var isPresented: Bool
    var expandsFromBottomTrailing = false
    @ViewBuilder let panel: () -> Panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isPresented)
            .overlayPreferenceValue(DeletionAnchorKey.self) { anchor in
                if isPresented {
                    GeometryReader { geometry in
                        ZStack {
                            Color.black.opacity(0.28)
                                .ignoresSafeArea()
                                .onTapGesture { dismiss() }
                                .accessibilityHidden(true)

                            DeletionPopoverLayout(anchor: anchor.map { geometry[$0] }, bottomInset: bottomInset) {
                                surface
                                    .accessibilityElement(children: .contain)
                                    .accessibilityAction(.escape) { dismiss() }
                                    .scaleEffect(expanded || reduceMotion ? 1 : 0.28,
                                                 anchor: expandsFromBottomTrailing ? .bottomTrailing : .center)
                                    .opacity(expanded ? 1 : 0)
                            }
                        }
                    }
                    .onAppear {
                        withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.24)) { expanded = true }
                    }
                    .onDisappear { expanded = false }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: isPresented)
    }

    private func dismiss() {
        withAnimation(.easeOut(duration: 0.16)) { isPresented = false }
    }

    @ViewBuilder private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 28)
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            panel().glassEffect(.regular, in: shape)
        } else {
            panel().background(.regularMaterial, in: shape)
        }
        #else
        panel().background(.regularMaterial, in: shape)
        #endif
    }
}

private struct DeletionPopoverLayout: Layout {
    let anchor: CGRect?
    let bottomInset: CGFloat
    private let margin: CGFloat = 12
    private let gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let panel = subviews.first else { return }
        let ideal = panel.sizeThatFits(.unspecified)
        let size = panel.sizeThatFits(ProposedViewSize(width: min(ideal.width, max(0, bounds.width - margin * 2)), height: nil))
        let top = bounds.minY + margin
        let bottom = bounds.maxY - max(margin, bottomInset + gap)
        let x = anchor.map { bounds.minX + $0.midX } ?? bounds.midX
        let left = min(max(x - size.width / 2, bounds.minX + margin), max(bounds.minX + margin, bounds.maxX - margin - size.width))
        let centered = top + max(0, bottom - top - size.height) / 2
        let y: CGFloat
        if let anchor {
            let below = bounds.minY + anchor.maxY + gap
            let above = bounds.minY + anchor.minY - gap - size.height
            if below >= top, below + size.height <= bottom { y = below }
            else if above >= top, above + size.height <= bottom { y = above }
            else { y = centered }
        } else {
            y = centered
        }
        panel.place(at: CGPoint(x: left + size.width / 2, y: y + size.height / 2), anchor: .center, proposal: ProposedViewSize(size))
    }
}

struct LibraryStatusMessage<Detail: View>: View {
    let state: LibraryStatusIcon.Status
    let title: String
    let identifier: String
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        VStack(spacing: 8) {
            LibraryStatusIcon(state: state)
            Text(title).font(.headline).accessibilityIdentifier(identifier)
            detail().font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .foregroundStyle(.primary)
        .tint(.primary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

struct LibraryStatusIcon: View {
    enum Status { case queue, loading, searching, disconnected, failed, empty }
    let state: Status
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false
    var body: some View {
        ZStack {
            switch state {
            case .queue:
                Image(systemName: "tray.and.arrow.down").font(.system(size: 28, weight: .medium))
            case .loading:
                Image(systemName: "tray.and.arrow.down").font(.system(size: 28, weight: .medium))
                    .appPulse(active: !reduceMotion)
            case .searching:
                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2).padding(4)
                Circle().trim(from: 0.05, to: 0.32).stroke(Color.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).padding(4)
                    .rotationEffect(.degrees(rotating && !reduceMotion ? 360 : 0))
                Image(systemName: "book.closed").font(.system(size: 23, weight: .medium)).offset(x: -3, y: -2)
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .bold)).offset(x: 12, y: 12)
            case .disconnected:
                Image(systemName: "wifi.slash").font(.system(size: 27, weight: .medium)).offset(y: -5)
                Capsule().fill(Color.primary.opacity(0.3)).frame(width: 24, height: 3).offset(y: 20)
            case .empty:
                RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.3), lineWidth: 1.5)
                    .frame(width: 23, height: 29).rotationEffect(.degrees(-14)).offset(x: -9, y: -1)
                Image(systemName: "book.closed").font(.system(size: 28, weight: .medium)).offset(x: 5, y: 2)
            case .failed:
                Image(systemName: "doc.text").font(.system(size: 27, weight: .medium)).offset(x: -4, y: -3)
                Image(systemName: "xmark.circle.fill").font(.system(size: 17, weight: .semibold)).offset(x: 12, y: 13)
            }
        }.symbolRenderingMode(.monochrome).foregroundStyle(.primary).frame(width: 62, height: 62).accessibilityHidden(true)
            .task(id: state == .searching && !reduceMotion) {
                rotating = false
                if state == .searching && !reduceMotion {
                    withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { rotating = true }
                }
            }
    }
}

struct JobProgressBar: View {
    let value: Double
    let reversed: Bool
    let tint: Color
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: reversed ? .trailing : .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(tint).frame(width: geometry.size.width * min(1, max(0, value)))
            }
        }.frame(height: 4).animation(.linear(duration: 0.2), value: value)
            .accessibilityLabel(reversed ? "PDF 合成进度，从右向左" : "图片下载进度")
            .accessibilityValue("\(Int(value * 100))%")
    }
}

private struct LogHistoryView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        List(store.logs) { entry in
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.text)
                Text(entry.date, style: .time).font(.caption).foregroundStyle(.secondary)
            }
        }.overlay { if store.logs.isEmpty { AppEmptyView("暂无提示", systemImage: "text.bubble") } }
            .navigationTitle("提示记录").navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
    }
}

struct ComicCardStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06), lineWidth: 0.7)
                .allowsHitTesting(false) }
    }
}

// Keep notice-only state out of ContentView so remembering the previous page
// does not invalidate the native pager a second time during its transition.
@MainActor private struct FloatingLibraryNotice: View {
    let store: AppStore
    let favorites: LibraryPageState
    let recommendations: LibraryPageState
    let tab: LibraryTab
    let onLogs: () -> Void
    @State private var lastNoticeTab: LibraryTab = .favorites
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        SharedLibraryNotice(store: store, favorites: favorites, recommendations: recommendations,
                            tab: tab == .preview ? lastNoticeTab : tab, isVisible: tab != .preview, onLogs: onLogs)
            .opacity(tab == .preview ? 0 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: tab == .preview)
            .allowsHitTesting(tab != .preview)
            .accessibilityHidden(tab == .preview)
            .onChangeCompat(of: tab) { _, page in
                if page != .preview && lastNoticeTab != page { lastNoticeTab = page }
            }
    }
}

// A single SwiftUI capsule stays outside the paged TabView.
@MainActor private struct SharedLibraryNotice: View {
    @ObservedObject var store: AppStore
    @ObservedObject var favorites: LibraryPageState
    @ObservedObject var recommendations: LibraryPageState
    let tab: LibraryTab
    let isVisible: Bool
    let onLogs: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            noticeText(.downloads)
            noticeText(.favorites)
            noticeText(.recommendations)
            noticeIcons
        }.foregroundStyle(.primary).frame(maxWidth: .infinity).frame(height: 66)
            .contentShape(Capsule())
            .onTapGesture { if tab == .downloads { onLogs() } }
            .modifier(NoticeCapsuleStyle(transparent: true))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(message(for: tab))
            .accessibilityAction { if tab == .downloads { onLogs() } }
            .accessibilityAddTraits(tab == .downloads ? .isButton : .isStaticText)
            .accessibilityRemoveTraits(tab == .downloads ? .isStaticText : .isButton)
            .accessibilityHidden(!isVisible)
            .accessibilityIdentifier("sharedNoticeCapsule")
    }
    private func noticeText(_ page: LibraryTab) -> some View {
        Text(message(for: page))
            .padding(.horizontal, 52)
            .frame(maxWidth: .infinity)
            .font(.caption)
            .monospacedDigit()
            .multilineTextAlignment(.center).lineLimit(2)
            .opacity(tab == page ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: tab)
    }
    private var noticeIcons: some View {
        HStack {
            Image(systemName: "text.bubble").font(.title3)
            Spacer()
            Image(systemName: "chevron.right").font(.caption2)
                .opacity(tab == .downloads ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: tab == .downloads)
        }.padding(.horizontal, 22)
    }
    private func message(for page: LibraryTab) -> String {
        if page == .downloads { return store.logs.first?.text ?? "准备就绪 · 下载文件保存在文件 App" }
        let state = page == .favorites ? favorites : recommendations
        let search = store.searchState(page == .favorites ? .favorites : .recommendations)
        let progress = state.globalSearch ? search.load : (page == .favorites ? store.favoriteLoad : store.recommendationLoad)
        let failure = state.globalSearch ? search.failure : (page == .favorites ? store.favoriteFailure : (store.recommendationFailure ?? store.favoriteFailure))
        let kind = !store.connected ? LibraryFailureKind.load : (state.globalSearch ? search.failureKind : (page == .favorites ? store.favoriteFailureKind : (store.recommendationFailureKind ?? store.favoriteFailureKind))) ?? .load
        let busy = store.signingIn || (state.globalSearch ? search.searching : (page == .favorites ? store.refreshing : (store.recommending || store.refreshing)))
        return failure.map { (kind == .network ? "网络已断开 · " : "加载失败 · ") + $0 }
            ?? (busy ? progress.text : (progress.fraction == 1 ? progress.stage : "准备就绪"))
    }
}

private struct NoticeCapsuleStyle: ViewModifier {
    var interactive = false
    var transparent = false
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !AppAppearance.forceTraditional {
            content.glassEffect(transparent ? .clear : .regular.interactive(interactive), in: Capsule())
                .contentShape(.accessibility, Rectangle())
        } else {
            traditional(content)
        }
        #else
        traditional(content)
        #endif
    }
    private func traditional(_ content: Content) -> some View {
        content.background(Color(uiColor: .secondarySystemGroupedBackground).opacity(transparent ? 0.85 : 1), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.16), lineWidth: 1).allowsHitTesting(false) }
    }
}

struct CoverPreview: View {
    let comic: Comic
    let preferences: Preferences
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18).fill(preferences.accent.opacity(0.12))
                        if let image { Image(uiImage: image).resizable().scaledToFit().comicImageBrightness().clipShape(RoundedRectangle(cornerRadius: 18)) }
                        else { ProgressView().controlSize(.large) }
                    }.frame(maxWidth: .infinity).frame(height: AppLayout(width: geometry.size.width, height: geometry.size.height).previewHeight)
                    Text(comic.title).font(.title2.bold())
                    Text(comic.reference).font(.subheadline).foregroundStyle(.secondary)
                    if !comic.tags.isEmpty { Text(comic.tags.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
                    HStack { Label(comic.folders.joined(separator: "、"), systemImage: "folder"); Spacer(); Text(comic.reason).foregroundStyle(.secondary) }.font(.footnote)
                }.padding().frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
            }.navigationTitle("封面详情").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Text("完成").foregroundStyle(.primary) }.tint(.primary) } }
        }.task {
            do { image = UIImage(data: try await CoverCache.shared.load(comic: comic, preferences: preferences)) } catch { }
        }.tint(preferences.accent).preferredColorScheme(preferences.colorScheme)
    }
}

struct CoverView: View {
    let comic: Comic
    let preferences: Preferences
    @State private var image: UIImage?
    var body: some View {
        LinearGradient(colors: [preferences.accent.opacity(0.2), preferences.accent.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill().comicImageBrightness() }
                else { Image(systemName: "book.closed.fill").foregroundStyle(preferences.accent.opacity(0.6)) }
            }
            .clipped().accessibilityHidden(true)
            .task(id: DownloadCatalog.key(comic)) {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--ui-fixture-v120") {
                    let varied = ProcessInfo.processInfo.arguments.contains("--thumbnail-layout-fixture")
                    let size = !varied ? CGSize(width: 90, height: 120) : (comic.id == "10002" ? CGSize(width: 360, height: 90) : CGSize(width: 90, height: 300))
                    image = UIGraphicsImageRenderer(size: size).image { context in
                        let color: UIColor = comic.id == "10001" ? .systemBlue : (comic.id == "10002" ? .systemOrange : .systemGreen)
                        color.setFill(); context.fill(CGRect(origin: .zero, size: size))
                    }
                    return
                }
                #endif
                do {
                    let thumbnail = try await CoverCache.shared.thumbnail(comic: comic, preferences: preferences)
                    try Task.checkCancellation()
                    image = thumbnail
                } catch { /* Cover failure does not block the queue. */ }
            }
    }
}
