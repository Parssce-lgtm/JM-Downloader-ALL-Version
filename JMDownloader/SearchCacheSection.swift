import SwiftUI

struct SearchCacheSection: View {
    @State private var entries: [ComicSearchCache.Entry] = []
    @State private var loading = true

    var body: some View {
        NavigationLink {
            SearchCacheDetails(entries: $entries)
        } label: {
            HStack {
                Text(tr("漫画搜索缓存"))
                Spacer()
                if loading { ProgressView() }
                else {
                    Text(entries.reduce(Int64(0)) { $0 + $1.bytes }, format: .byteCount(style: .file))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .accessibilityIdentifier("searchCacheUsage")
        .task {
            entries = await ComicSearchCache.shared.entries()
            loading = false
        }
    }
}

private struct SearchCacheDetails: View {
    @Binding var entries: [ComicSearchCache.Entry]
    @State private var selected: ComicSearchCache.Entry?
    @State private var deleting = false
    @State private var failure: String?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if entries.isEmpty { AppEmptyView(tr("暂无缓存"), systemImage: "magnifyingglass") }
                ForEach(entries) { entry in
                    Button { selected = entry } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "magnifyingglass").frame(width: 36)
                            Text(verbatim: entry.label).font(.subheadline.weight(.medium)).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 6)
                            Text(entry.bytes, format: .byteCount(style: .file))
                                .font(.subheadline).monospacedDigit().fixedSize()
                        }
                        .foregroundStyle(.primary)
                        .padding(12).frame(minHeight: 64).modifier(ComicCardStyle())
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(deleting)
                        .accessibilityLabel(entry.label)
                        .accessibilityValue(Text(entry.bytes, format: .byteCount(style: .file)))
                }
            }.padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(tr("漫画搜索缓存"))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(tr("删除此缓存？"), isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), titleVisibility: .visible) {
            if let selected {
                Button(tr("删除"), role: .destructive) {
                    deleting = true
                    Task {
                        do { try await ComicSearchCache.shared.remove(selected.id) }
                        catch { failure = error.localizedDescription }
                        entries = await ComicSearchCache.shared.entries()
                        deleting = false
                    }
                }
            }
            Button(tr("取消"), role: .cancel) { selected = nil }
        }
        .alert(tr("清理失败"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(tr("好"), role: .cancel) { failure = nil }
        } message: { Text(tr(failure ?? "")) }
    }
}
