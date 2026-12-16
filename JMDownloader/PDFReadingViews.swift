import SwiftUI

struct PDFContinueReadingSection: View {
    @ObservedObject var reading: PDFReadingStore
    let files: [LocalPDF]
    @Binding var expanded: Bool
    let open: (PDFReadingItem) -> Void

    var body: some View {
        let unfinished = reading.history(in: files).filter(\.canContinue)
        DisclosureGroup(isExpanded: $expanded) {
            LazyVStack(spacing: 0) {
                if unfinished.isEmpty {
                    Text(tr("暂无未读完的漫画")).font(.caption).foregroundStyle(.secondary).padding(.vertical, 12)
                }
                ForEach(unfinished) { item in
                    Button { open(item) } label: {
                        PDFReadingRow(item: item, showsDate: false)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("resumePDF-" + item.id)
                    if item.id != unfinished.last?.id { Divider().padding(.leading, 72) }
                }
            }
            .padding(.top, 6)
            .allowsHitTesting(expanded)
            .accessibilityHidden(!expanded)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "book").frame(width: 24)
                Text(tr("继续阅读")).lineLimit(1)
                Spacer(minLength: 8)
                Text(unfinished.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
        .disclosureGroupStyle(PDFCategoryDisclosureStyle(identifier: "reading"))
    }
}

private struct PDFReadingRow: View {
    let item: PDFReadingItem
    let showsDate: Bool

    var body: some View {
        HStack(spacing: 12) {
            PDFPageImage(url: item.file.url, index: item.file.coverIndex, width: 160)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .frame(width: 48, height: 68)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.file.title).font(.subheadline.weight(.semibold))
                    .lineLimit(2).multilineTextAlignment(.leading)
                HStack {
                    Text(item.finished ? tr("已读完") : String(format: tr("第 %ld / %ld 页"), item.page + 1, item.file.pages))
                        .monospacedDigit()
                    Spacer(minLength: 4)
                    if showsDate && item.date != .distantPast {
                        Text(item.date, format: .dateTime.month().day().hour().minute())
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if !item.finished {
                    ProgressView(value: item.progress).tint(.primary).accessibilityHidden(true)
                }
            }
        }
    }
}

struct PDFReadingHistoryView: View {
    @ObservedObject var reading: PDFReadingStore
    let files: [LocalPDF]
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @State private var failure: String?

    var body: some View {
        let items = reading.history(in: files)
        let now = Date()
        let sections = Dictionary(grouping: items) { $0.period(now: now) }
        NavigationStack {
            Group {
                if items.isEmpty {
                    AppEmptyView(tr("暂无阅读历史"), systemImage: "clock")
                } else {
                    List {
                        ForEach(PDFReadingItem.Period.allCases, id: \.self) { period in
                            if let rows = sections[period] {
                                Section(period.title) {
                                    ForEach(rows) { item in
                                        NavigationLink(value: item.id) {
                                            PDFReadingRow(item: item, showsDate: true)
                                        }
                                        .accessibilityIdentifier("historyPDF-" + item.id)
                                    }
                                    .onDelete { offsets in
                                        do { try reading.removeHistory(Set(offsets.map { rows[$0].id })) }
                                        catch { failure = error.localizedDescription }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationDestination(for: String.self) { id in
                if let item = items.first(where: { $0.id == id }) {
                    ContinuousPDFReader(file: item.file, reading: reading, startPage: item.page,
                                        onSaveFailure: { failure = $0 })
                }
            }
            .navigationTitle(tr("阅读历史"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("清空")) { confirmClear = true }
                        .disabled(!reading.hasHistory)
                        .accessibilityIdentifier("clearPDFHistory")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("完成")) { dismiss() }.accessibilityIdentifier("closePDFHistory")
                }
            }
            .alert(tr("清空阅读历史？"), isPresented: $confirmClear) {
                Button(tr("取消"), role: .cancel) {}
                Button(tr("清空"), role: .destructive) {
                    do { try reading.clearHistory() }
                    catch { failure = error.localizedDescription }
                }
            } message: {
                Text(tr("将清除所有阅读进度，保留书签和 PDF 文件。"))
            }
            .readingFailure($failure)
        }
    }
}

struct PDFBookmarksView: View {
    let document: ReaderDocument
    let renderer: PDFReaderRenderer
    @ObservedObject var reading: PDFReadingStore
    let currentPage: Int
    let pageCount: Int
    let jump: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: PDFBookmark?
    @State private var note = ""
    @State private var failure: String?

    var body: some View {
        let bookmarks = reading.bookmarks(for: document.id, count: pageCount)
        let current = bookmarks.first { $0.page == currentPage }
        NavigationStack {
            List {
                Section {
                    Button {
                        if let current { edit(current) }
                        else { save(page: currentPage, note: "") }
                    } label: {
                        Label(String(format: current == nil ? tr("添加第 %ld 页书签") : tr("编辑第 %ld 页书签"), currentPage + 1),
                              systemImage: current == nil ? "bookmark" : "bookmark.fill")
                    }
                    .accessibilityIdentifier("bookmarkCurrentPDFPage")
                }
                Section {
                    ForEach(bookmarks) { bookmark in
                        HStack(spacing: 12) {
                            Button {
                                jump(bookmark.page)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    BookmarkThumbnail(document: document, renderer: renderer, page: bookmark.page)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .frame(width: 40, height: 56).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(String(format: tr("第 %ld 页"), bookmark.page + 1)).font(.headline)
                                        if !bookmark.note.isEmpty {
                                            Text(bookmark.note).font(.subheadline).foregroundStyle(.secondary)
                                                .lineLimit(2).multilineTextAlignment(.leading)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if currentPage == bookmark.page {
                                        Image(systemName: "checkmark").font(.caption.weight(.semibold))
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("jumpPDFBookmark-\(bookmark.page)")
                            Button { edit(bookmark) } label: {
                                Image(systemName: "pencil").frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(tr("编辑书签"))
                            .accessibilityIdentifier("editPDFBookmark-\(bookmark.page)")
                        }
                        .swipeActions {
                            Button(role: .destructive) { save(page: bookmark.page, note: nil) } label: {
                                Label(tr("删除"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle(tr("书签"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("完成")) { dismiss() }.accessibilityIdentifier("closePDFBookmarks")
                }
            }
            .alert(tr("编辑书签"), isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
                   presenting: editing) { bookmark in
                TextField(tr("备注（选填）"), text: $note)
                Button(tr("保存")) { save(page: bookmark.page, note: note) }
                Button(tr("删除书签"), role: .destructive) { save(page: bookmark.page, note: nil) }
                Button(tr("取消"), role: .cancel) {}
            }
            .readingFailure($failure)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func edit(_ bookmark: PDFBookmark) {
        note = bookmark.note
        editing = bookmark
    }

    private func save(page: Int, note: String?) {
        do { try reading.setBookmark(document.id, page: page, count: pageCount, note: note) }
        catch { failure = error.localizedDescription }
    }
}

private struct BookmarkThumbnail: View {
    let document: ReaderDocument
    let renderer: PDFReaderRenderer
    let page: Int
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().comicImageBrightness() }
            else { Image(systemName: "bookmark").foregroundStyle(.secondary) }
        }
        .task(id: page) {
            guard let result = try? await document.image(at: page, width: 150, using: renderer),
                  !Task.isCancelled else { return }
            image = result
        }
        .onDisappear { image = nil }
    }
}

private extension View {
    func readingFailure(_ message: Binding<String?>) -> some View {
        alert(tr("操作未完成"), isPresented: Binding(get: { message.wrappedValue != nil }, set: {
            if !$0 { message.wrappedValue = nil }
        })) {
            Button(tr("好"), role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
