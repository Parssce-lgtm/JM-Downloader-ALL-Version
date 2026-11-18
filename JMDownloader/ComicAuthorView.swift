import SwiftUI

struct ComicAuthorView: View {
    @ObservedObject var store: AppStore
    let comic: Comic?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutDirection) private var layoutDirection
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
        GeometryReader { geometry in
            let layout = AppLayout(width: geometry.size.width, height: geometry.size.height)
            let thumbnails = store.preferences.thumbnailPreviewEnabled == true
            let owner = comic.flatMap { store.accountForComics(on: $0.source) }
            let jobs = Dictionary(store.jobs.lazy.filter { $0.owner == owner }.map {
                (DownloadCatalog.key($0.comic), $0)
            }, uniquingKeysWith: { $0.state.sortPriority <= $1.state.sortPriority ? $0 : $1 })
            ScrollView {
                LazyVStack(spacing: 9) {
                    if authors.count > 1 {
                        Picker("作者", selection: $selectedAuthor) {
                            ForEach(authors, id: \.self) { Text($0).tag($0) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if works.isEmpty { status }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: thumbnails ? 3 : 1), spacing: 9) {
                        ForEach(works) { work in
                            authorCard(work, job: jobs[DownloadCatalog.key(work)], thumbnails: thumbnails, width: layout.thumbnailCardWidth)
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
            .scrollIndicators(.hidden)
            .refreshable {
                guard !loading else { return }
                if selectedAuthor.isEmpty { await loadAuthors() }
                else { await loadWorks(by: selectedAuthor, replacing: failure == nil) }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        guard layoutDirection == .leftToRight,
                              value.startLocation.x >= geometry.size.width - 32,
                              value.translation.width < -75,
                              abs(value.translation.width) > abs(value.translation.height) * 2 else { return }
                        dismiss()
                    }
            )
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(selectedAuthor.isEmpty ? "作者信息" : selectedAuthor)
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
        .alert("是否下载该漫画？", isPresented: Binding(
            get: { excludedDownload != nil }, set: { if !$0 { excludedDownload = nil } }
        ), presenting: excludedDownload) { work in
            Button("确认") { download(work, confirmed: true) }
        } message: { _ in
            Text("该漫画在黑名单中")
        }
    }

    private var status: some View {
        LibraryStatusMessage(
            state: loading ? .loading : (failure == nil ? .empty : .failed),
            title: loading ? "正在加载" : (failure == nil ? "暂无漫画作品" : "加载失败"),
            identifier: "authorLibraryStatus"
        ) {
            if !loading, let failure {
                Text(failure)
                if comic != nil { Button("重试") { retry += 1 } }
            } else if !loading && authors.isEmpty {
                Text("平台未提供作者信息")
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
                    AppButton("详细信息", systemImage: "info.circle") { detailComic = work }
                    AppButton("下载", systemImage: "arrow.down") { download(work) }
                        .disabled(job?.state.isRunning == true || store.isDownloaded(work) || store.scanningDownloads)
                    AppButton("在线预览", systemImage: "book") { onlineComic = work }
                    AppButton("拉入黑名单", systemImage: "nosign") { store.addToBlacklist([work]) }
                        .disabled(store.isComicBlacklisted(work))
                }.equatable()
            }

            if thumbnails, let job, job.state != .deleted {
                if job.state == .completed {
                    Image(systemName: "checkmark").font(.caption.weight(.semibold))
                        .foregroundStyle(.primary).frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle()).padding(10)
                        .accessibilityLabel("已完成")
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
                        Text(job.state.label).foregroundStyle(.secondary)
                        Spacer()
                        Text(job.progressLabel)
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
        guard let owner = store.accountForComics(on: work.source) else {
            store.alert = "请先登录 \(work.source.label)。"
            return
        }
        if !confirmed && store.isAutomaticExcluded(work, owner: owner) {
            excludedDownload = work
        } else {
            store.enqueue([work], confirmedExcluded: confirmed, forAccount: owner)
        }
    }

    @MainActor private func loadAuthors() async {
        loading = true
        failure = nil
        defer { if !Task.isCancelled && selectedAuthor.isEmpty { loading = false } }
        guard let comic else {
            failure = "这个 PDF 没有关联的平台漫画。"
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
                let added = result.comics.filter { seen.insert($0.id).inserted }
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
        guard let source = comic?.source, let owner = store.accountForComics(on: source),
              let api = store.clients[owner] else {
            throw JMError.message("请先登录 \(comic?.source.label ?? "漫画平台")。")
        }
        do { return try await operation(api) }
        catch JMError.authenticationExpired {
            try Task.checkCancellation()
            let renewed = try await store.renewSession(owner)
            return try await operation(renewed)
        }
    }
}
