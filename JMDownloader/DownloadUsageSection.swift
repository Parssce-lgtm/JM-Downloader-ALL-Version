import SwiftUI

struct DownloadUsageItem: Identifiable, Sendable {
    let id: String
    let comicKey: String?
    let file: URL
    let title: String
    let bookmark: Data?
    let modified: Date?
    var bytes: Int64

    func thumbnail() async throws -> CGImage {
        let folder = try bookmark.map { try DownloadDirectory.resolve($0) }
        let scoped = folder?.startAccessingSecurityScopedResource() == true
        defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        return try await PDFPageLayout.image(url: file, page: 0, width: 150)
    }
}

struct DownloadUsageSection: View {
    @ObservedObject var store: AppStore
    @Environment(\.locale) private var locale
    var body: some View {
        Section {
            NavigationLink {
                DownloadUsageDetails(store: store)
            } label: {
                HStack {
                    Text(tr("漫画下载占用"))
                    Spacer()
                    if store.scanningDownloads && store.downloadUsage.isEmpty { ProgressView() }
                    else {
                        Text(store.downloadUsage.reduce(Int64(0)) { $0 + $1.bytes },
                             format: .byteCount(style: .file).locale(locale))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }.accessibilityIdentifier("downloadUsage")
            SearchCacheSection()
        }
        .task(id: store.jobs.filter { $0.state == .completed }.map(\.id)) {
            if !store.scanningDownloads { store.scanDownloadDirectory() }
        }
    }
}

private struct DownloadUsageDetails: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if store.downloadUsage.isEmpty {
                    if store.scanningDownloads { ProgressView().padding() }
                    else { AppEmptyView(tr("暂无已下载漫画"), systemImage: "books.vertical") }
                }
                ForEach(store.downloadUsage.filter { item in
                    store.pdfLibrary.arrangement.privateKeys?.contains(item.comicKey ?? "file:" + item.file.lastPathComponent) != true
                }) { item in DownloadUsageRow(item: item) }
            }.padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(tr("漫画下载占用"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DownloadUsageRow: View {
    let item: DownloadUsageItem
    @State private var cover: CGImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let cover { Image(decorative: cover, scale: 1).resizable().scaledToFill().comicImageBrightness() }
                else { Image(systemName: "book.closed").foregroundStyle(.secondary) }
            }
            .frame(width: 48, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
                if let key = item.comicKey {
                    Text(key.replacingOccurrences(of: "jmcomic:", with: "JMComic ").replacingOccurrences(of: "picacg:", with: "PicACG "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(item.bytes, format: .byteCount(style: .file))
                .font(.subheadline).monospacedDigit().fixedSize()
        }
        .padding(12).frame(minHeight: 92).modifier(ComicCardStyle())
        .accessibilityElement(children: .combine)
        .task(id: item.file.path + String(describing: item.modified)) {
            let image = try? await item.thumbnail()
            if !Task.isCancelled { cover = image }
        }
        .onDisappear { cover = nil }
    }
}
