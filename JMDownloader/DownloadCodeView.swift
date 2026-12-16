import SwiftUI

struct DownloadCodeShareView: View {
    let share: ComicDownloadCode.Share
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var qr: UIImage?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(String(format: tr("%ld 部漫画"), share.count), systemImage: "books.vertical")
                    Text(tr("在另一台设备开启下载码分享，然后前往下载任务 → 更多 → 粘贴下载码即可下载。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let qr {
                    Section {
                        let image = Image(uiImage: qr)
                        image.interpolation(.none).resizable().scaledToFit().frame(maxHeight: 252)
                            .padding(20).background(.white).frame(maxWidth: .infinity)
                        ShareLink(item: image, preview: SharePreview(tr("下载码"), image: image)) {
                            Label(tr("分享二维码"), systemImage: "qrcode")
                        }
                    }
                } else if share.code.utf8.count > 2953 {
                    Text(tr("下载码过长，请分批生成二维码或分享文本。")).font(.footnote)
                }
                Section(tr("下载码")) {
                    Text(share.code).font(.system(.caption, design: .monospaced))
                        .lineLimit(6).truncationMode(.middle)
                    Button {
                        UIPasteboard.general.string = share.code
                        copied = true
                    } label: { Label(copied ? tr("已复制下载码") : tr("复制下载码"), systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .accessibilityIdentifier("copyDownloadCode")
                    ShareLink(item: share.code) { Label(tr("分享下载码"), systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("sendDownloadCode")
                }
            }
            .task(id: share.code) {
                qr = DownloadQR.image(share.code)
                DownloadCodeHistory.save(share.code)
            }
            .navigationTitle(tr("分享下载码")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
        }.tint(.primary)
    }
}

struct DownloadCodeImportView: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failure: String?
    @State private var preview: CodePreview?
    @State private var recent = UserDefaults.standard.stringArray(forKey: DownloadCodeHistory.key) ?? []
    init(store: AppStore, initialCode: String = "") {
        self.store = store
        _text = State(initialValue: initialCode)
    }

    private func showPreview(_ value: String) {
        text = value
        do {
            let plan = try store.downloadCodePlan(value, preview: true)
            preview = CodePreview(text: value, rows: try ComicDownloadCode.decode(value), plan: plan)
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(tr("粘贴完整下载码")) {
                    TextEditor(text: $text)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .frame(minHeight: 88)
                        .accessibilityLabel(tr("下载码")).accessibilityIdentifier("downloadCodeInput")
                    PasteButton(payloadType: String.self) { values in
                        text = values.joined(separator: "\n")
                        failure = nil
                    }.tint(.primary)
                    DownloadQRInput(accept: showPreview, failure: $failure)
                }
                Section {
                    if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
                    Button(tr("预览下载内容")) { showPreview(text) }
                        .disabled(text.isEmpty || store.scanningDownloads || store.preferences.downloadCodeEnabled != true)
                        .accessibilityIdentifier("previewDownloadCode")
                    if store.scanningDownloads { Text(tr("正在读取下载目录，请稍后…")).font(.footnote) }
                }
                if !recent.isEmpty {
                    Section(tr("最近的下载码")) {
                        ForEach(recent, id: \.self) { code in
                            Button { showPreview(code) } label: {
                                Text(code).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                            }
                        }.onDelete { offsets in
                            recent.remove(atOffsets: offsets)
                            UserDefaults.standard.set(recent, forKey: DownloadCodeHistory.key)
                        }
                    }
                }
            }
            .navigationTitle(tr("粘贴下载码")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("取消")) { dismiss() } } }
            .sheet(item: $preview) { data in
                CodeSelectionView(store: store, data: data) { dismiss() }
            }
        }
        .tint(.primary)
        .preferredColorScheme(store.preferences.colorScheme)
    }
}

private struct CodePreview: Identifiable {
    let id = UUID()
    let text: String
    let rows: [Comic]
    let plan: ComicDownloadCode.ImportPlan
    var eligible: Set<String> {
        Set(plan.queued.values.flatMap { $0 }.map { ComicDownloadCode.importKey(DownloadCatalog.key($0)) })
    }
}

private struct CodeSelectionView: View {
    let store: AppStore
    let data: CodePreview
    let finish: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()
    @State private var result: String?
    @State private var failure: String?

    var body: some View {
        let eligible = data.eligible
        let plan = data.plan
        NavigationStack {
            List {
                Section {
                    Text(String(format: tr("已下载 %ld · 进行中 %ld · 已过滤 %ld"), plan.downloaded, plan.running, plan.blocked))
                        .font(.footnote).foregroundStyle(.secondary)
                    if !plan.missingPlatforms.isEmpty {
                        Text(String(format: tr("请先登录 %@，再导入下载码。"), plan.missingPlatforms.map(\.label).sorted().joined(separator: "、")))
                    }
                    Button(selection == eligible ? tr("取消全选") : tr("全选")) {
                        selection = selection == eligible ? [] : eligible
                    }.disabled(eligible.isEmpty)
                }
                Section(String(format: tr("%ld 部漫画"), data.rows.count)) {
                    ForEach(data.rows, id: \.reference) { comic in
                        let key = DownloadCatalog.key(comic)
                        Button {
                            if !selection.insert(key).inserted { selection.remove(key) }
                        } label: {
                            HStack {
                                Image(systemName: selection.contains(key) ? "checkmark.circle.fill" : "circle")
                                Text(comic.title).lineLimit(2)
                            }
                        }.disabled(!eligible.contains(key))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if let failure { Text(failure).font(.footnote) }
                    Button {
                        do {
                            result = try store.importDownloadCode(data.text, selection: selection)
                            DownloadCodeHistory.save(data.text)
                        } catch { failure = error.localizedDescription }
                    } label: {
                        Text(tr("开始下载") + " (\(selection.count))").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered).tint(.primary)
                        .disabled(selection.isEmpty).accessibilityIdentifier("downloadFromCode")
                }.padding().background(.regularMaterial)
            }
            .navigationTitle(tr("预览下载内容")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("取消")) { dismiss() } } }
            .onAppear { selection = eligible }
            .alert(tr("下载码已导入"), isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
                Button(tr("好")) { dismiss(); finish() }
            } message: { Text(result ?? "") }
        }
    }
}
