import SwiftUI

struct ComicAuthorView: View {
    @ObservedObject var store: AppStore
    let comic: Comic?
    var showsSavedAuthors = false
    private var owner: String? {
        if showsSavedAuthors { return store.account.isEmpty ? nil : store.account }
        return comic.flatMap { store.accountForComics(on: $0.source) }
    }
    private var savedAuthors: [String] {
        guard let owner else { return [] }
        return store.libraries[owner]?.savedAuthors ?? []
    }

    private func toggleSavedAuthor() {
        guard let owner, !selectedAuthor.isEmpty else { return }
        let old = savedAuthors
        var updated = old
        if let index = updated.firstIndex(of: selectedAuthor) { updated.remove(at: index) }
        else { updated.append(selectedAuthor) }
        store.libraries[owner, default: Library()].savedAuthors = updated
        if !store.persist() { store.libraries[owner]?.savedAuthors = old }
        else if !updated.contains(selectedAuthor) { store.setSubscription(nil, owner: owner, author: selectedAuthor) }
    }

    private func syncSavedAuthors() {
        guard showsSavedAuthors else { return }
        authors = savedAuthors
        if !authors.contains(selectedAuthor) {
            requestID = UUID()
            works = []
            page = 0
            hasMore = false
            failure = nil
            selectedAuthor = authors.first ?? ""
            loading = !selectedAuthor.isEmpty
        }
    }
    @Environment(\.dismiss) private var dismiss
    @State private var authors: [String] = []
    @State private var selectedAuthor = ""
    @State private var works: [Comic] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var loading = true
    @State private var failure: String?
    @State private var retry = 0
    @State private var onlineComic: Comic?
    @State private var detailComic: Comic?
    @State private var excludedDownload: Comic?
    @State private var requestID = UUID()

    var body: some View {
        authorList
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(showsSavedAuthors ? tr("已收藏的作者") : (selectedAuthor.isEmpty ? tr("作者信息") : selectedAuthor))
        .toolbar { authorToolbar }
        .onChangeCompat(of: savedAuthors) { _, _ in syncSavedAuthors() }
        .navigationBarTitleDisplayMode(.inline)
        .tint(.primary)
        .task(id: retry) {
            if selectedAuthor.isEmpty { await loadAuthors() }
            else { await loadWorks(by: selectedAuthor, replacing: false) }
        }
        .task(id: selectedAuthor) {
            guard !selectedAuthor.isEmpty else { return }
            await loadWorks(by: selectedAuthor, replacing: true)
        }
        .sheet(item: $onlineComic) { OnlineComicReader(store: store, comic: $0) }
        .sheet(item: $detailComic) { CoverPreview(comic: $0, preferences: store.preferences) }
        .alert(tr("是否下载该漫画？"), isPresented: Binding(
            get: { excludedDownload != nil }, set: { if !$0 { excludedDownload = nil } }
        ), presenting: excludedDownload) { work in
            Button(tr("确认")) { download(work, confirmed: true) }
        } message: { _ in
            Text(tr("该漫画在黑名单中"))
        }
    }

    @ToolbarContentBuilder private var authorToolbar: some ToolbarContent {
        if !selectedAuthor.isEmpty && owner != nil {
            ToolbarItem(placement: .navigationBarTrailing) {
                if showsSavedAuthors {
                    Menu {
                        AppButton(tr("取消收藏"), systemImage: "star.slash", action: toggleSavedAuthor)
                        Menu {
                            Picker(tr("查看其他作者"), selection: $selectedAuthor) {
                                ForEach(authors, id: \.self) { name in Text(name).tag(name) }
                            }.pickerStyle(.inline)
                        } label: { Label(tr("查看其他作者"), systemImage: "person.2") }
                        .disabled(authors.count < 2)
                    } label: { Image(systemName: "ellipsis").foregroundStyle(.primary) }
                    .menuOrder(.fixed)
                    .accessibilityLabel(tr("更多"))
                    .accessibilityIdentifier("savedAuthorsMore")
                } else {
                    let saved = savedAuthors.contains(selectedAuthor)
                    Button(action: toggleSavedAuthor) {
                        Image(systemName: saved ? "star.fill" : "star")
                    }.accessibilityLabel(saved ? tr("取消收藏作者") : tr("收藏作者"))
                }
            }
        }
    }

    private var authorList: some View {
        GeometryReader { geometry in
            let layout = AppLayout(width: geometry.size.width, height: geometry.size.height)
            let thumbnails = store.preferences.thumbnailPreviewEnabled == true
            let owner = self.owner
            let jobs = Dictionary(store.jobs.lazy.filter { $0.owner == owner }.map {
                (DownloadCatalog.key($0.comic), $0)
            }, uniquingKeysWith: { $0.state.sortPriority <= $1.state.sortPriority ? $0 : $1 })
            ScrollView {
                LazyVStack(spacing: 9) {
                    if showsSavedAuthors, let owner, !selectedAuthor.isEmpty {
                        SubscriptionControls(store: store, author: selectedAuthor, owner: owner) {
                            Task { await loadWorks(by: selectedAuthor, replacing: true) }
                        }
                    }
                    if !showsSavedAuthors && authors.count > 1 {
                        Picker(tr("作者"), selection: $selectedAuthor) {
                            ForEach(authors, id: \.self) { Text($0).tag($0) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if works.isEmpty { status }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: thumbnails ? 3 : 1), spacing: 9) {
                        ForEach(works) { work in
                            authorCard(work, job: jobs[DownloadCatalog.key(work)], thumbnails: thumbnails, width: layout.thumbnailCardWidth)
                                .overlay(alignment: .topLeading) {
                                    if let owner, store.libraries[owner]?.subscriptions?[selectedAuthor]?.unread.contains(work.id) == true {
                                        Circle().fill(.primary).frame(width: 9, height: 9)
                                            .padding(3).background(.regularMaterial, in: Circle()).padding(5)
                                            .accessibilityLabel(tr("新作品")).allowsHitTesting(false)
                                    }
                                }
                        }
                    }
                    if !works.isEmpty && hasMore && failure == nil {
                        Color.clear.frame(height: 1)
                            .accessibilityHidden(true)
                            .task(id: page) {
                                await loadWorks(by: selectedAuthor, replacing: false)
                            }
                    }
                }
                .padding(.horizontal, layout.sideInset)
                .padding(.vertical, 8)
                .frame(maxWidth: layout.contentWidth)
                .frame(maxWidth: .infinity)
            }
            .id(selectedAuthor)
            .scrollIndicators(.hidden)
            .refreshable {
                guard !loading else { return }
                if selectedAuthor.isEmpty { await loadAuthors() }
                else { await loadWorks(by: selectedAuthor, replacing: failure == nil) }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        guard value.translation.width > 75,
                              abs(value.translation.width) > abs(value.translation.height) * 2 else { return }
                        dismiss()
                    }
            )
        }
    }

    private var status: some View {
        LibraryStatusMessage(
            state: loading ? .loading : (failure == nil ? .empty : .failed),
            title: loading ? tr("正在加载") : (failure != nil ? tr("加载失败") : (showsSavedAuthors && authors.isEmpty ? tr("暂无已收藏的作者") : tr("暂无漫画作品"))),
            identifier: "authorLibraryStatus"
        ) {
            if !loading, let failure {
                Text(tr(failure))
                if comic != nil || showsSavedAuthors { Button(tr("重试")) { retry += 1 } }
            } else if !loading && authors.isEmpty {
                Text(showsSavedAuthors ? tr("在作者主页点击星标即可收藏") : tr("平台未提供作者信息"))
            }
        }
    }

    private func authorCard(_ work: Comic, job: DownloadJob?, thumbnails: Bool, width: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            Button { detailComic = work } label: {
                if thumbnails {
                    ComicThumbnailFace(cardWidth: width) {
                        CoverView(comic: work, preferences: store.preferences)
                    }
                } else {
                    authorRow(work, job: job)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(work.title)
            .contextMenu {
                StableControl(key: ComicContextMenuState(owner: ObjectIdentifier(store), account: store.account, comic: work, reference: "author", flags: [job?.state.isRunning == true, store.isDownloaded(work), store.scanningDownloads, store.isComicBlacklisted(work)])) {
                    AppButton(tr("下载"), systemImage: "arrow.down") { download(work) }
                        .disabled(job?.state.isRunning == true || store.isDownloaded(work))
                    AppButton(tr("在线预览"), systemImage: "book") { onlineComic = work }
                    AppButton(tr("拉入黑名单"), systemImage: "nosign") { store.addToBlacklist([work], forAccount: owner) }
                        .disabled(store.isAutomaticExcluded(work, owner: owner))
                }.equatable()
            }

            if thumbnails, let job, job.state != .deleted {
                if job.state == .completed {
                    Image(systemName: "checkmark").font(.caption.weight(.semibold))
                        .foregroundStyle(.primary).frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle()).padding(10)
                        .accessibilityLabel(tr("已完成"))
                } else {
                    ThumbnailProgressButton(job: job) {
                        if job.state.isRunning { store.engine.pause(job.id) }
                        else { download(work) }
                    }
                    .padding(3)
                }
            }
        }
    }

    private func authorRow(_ work: Comic, job: DownloadJob?) -> some View {
        HStack(spacing: 10) {
            CoverView(comic: work, preferences: store.preferences)
                .frame(width: 48, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 5) {
                Text(work.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let job, job.state != .deleted {
                    JobProgressBar(value: job.displayProgress, reversed: job.state == .exporting)
                    HStack {
                        Text(tr(job.state.label)).foregroundStyle(.secondary)
                        Spacer()
                        Text(tr(job.progressLabel))
                    }.font(.caption2).monospacedDigit()
                } else {
                    Text(work.reference).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(minHeight: 92)
        .modifier(ComicCardStyle())
        .contentShape(Rectangle())
    }

    private func download(_ work: Comic, confirmed: Bool = false) {
        guard let owner, store.clients[owner] != nil else {
            store.alert = String(format: tr("请先登录 %@。"), work.source.label)
            return
        }
        if !confirmed && store.isAutomaticExcluded(work, owner: owner) {
            excludedDownload = work
        } else {
            store.enqueueAuthorWork(work, owner: owner, confirmed: confirmed)
        }
    }

    @MainActor private func loadAuthors() async {
        loading = true
        failure = nil
        defer { if !Task.isCancelled && selectedAuthor.isEmpty { loading = false } }
        if showsSavedAuthors { syncSavedAuthors(); return }
        guard let comic else {
            failure = tr("这个 PDF 没有关联的平台漫画。")
            return
        }
        do {
            let names = try await withSession { try await $0.authors(for: comic) }
            try Task.checkCancellation()
            var seen = Set<String>()
            authors = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
            selectedAuthor = authors.first ?? ""
        } catch {
            if !Task.isCancelled { failure = AppStore.friendly(error) }
        }
    }

    @MainActor private func loadWorks(by author: String, replacing: Bool) async {
        guard !author.isEmpty, selectedAuthor == author, replacing || !loading else { return }
        let request = UUID()
        requestID = request
        if replacing {
            works = []
            page = 0
            hasMore = false
        }
        loading = true
        failure = nil
        defer { if request == requestID { loading = false } }
        do {
            var next = page + 1
            var seen = Set(works.map(\.id))
            while true {
                try Task.checkCancellation()
                let result = try await withSession { try await $0.works(by: author, page: next) }
                try Task.checkCancellation()
                guard request == requestID, selectedAuthor == author else { return }
                guard let owner else { return }
                let source = ComicPlatform.ofAccount(owner)
                let added = result.comics.compactMap { item -> Comic? in
                    guard seen.insert(item.id).inserted else { return nil }
                    var work = item
                    work.platform = source
                    return work
                }
                works += added
                page = next
                hasMore = result.hasMore
                if !added.isEmpty || !hasMore { break }
                next += 1
            }
        } catch {
            if !Task.isCancelled && request == requestID && selectedAuthor == author {
                failure = AppStore.friendly(error)
            }
        }
    }

    @MainActor private func withSession<Value: Sendable>(
        _ operation: (any ComicAPI) async throws -> Value
    ) async throws -> Value {
        guard let owner,
              let api = store.clients[owner] else {
            throw JMError.message(String(format: tr("请先登录 %@。"), comic?.source.label ?? tr("漫画平台")))
        }
        do { return try await operation(api) }
        catch JMError.authenticationExpired {
            try Task.checkCancellation()
            let renewed = try await store.renewSession(owner)
            return try await operation(renewed)
        }
    }
}
