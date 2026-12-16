import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

// A closed, credential-free schema. Never serialize AppSnapshot or URL bookmarks here.
struct LibraryTransfer: Codable, Sendable {
    let format: String
    let version: Int
    let platform: ComicPlatform
    let authors: [String]
    let blocked: Set<String>
    let pinned: Set<String>
    let collections: [String: Set<String>]
    let reading: [String: PDFReadingStore.Record]
    let options: Options

    struct Options: Codable, Sendable {
        let brightness: Int
        let appearance: String
        let thumbnails: Bool
        let categorized: Bool
        let tagBlacklist: String
        let titleBlacklist: String
        let language: String
        let rememberPage: Bool
        let concurrency: Int
        let hideCompleted: Bool
        let hideDeleted: Bool
        let favoritesCategorized: Bool
        let recommendationsCategorized: Bool
    }

    static let limit = 16 * 1024 * 1024
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw JMError.message(tr("备份文件过大")) }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.format == "JM-Library", value.version == 1, (1...3).contains(value.options.brightness),
              (1...12).contains(value.options.concurrency),
              value.authors.allSatisfy({ !$0.isEmpty && $0.count <= 512 }),
              value.collections.keys.allSatisfy({ !$0.isEmpty && $0.count <= 512 }),
              value.reading.allSatisfy({ name, entry in
                  name.lowercased().hasSuffix(".pdf") && !name.contains("/") && !name.contains("\\") &&
                  (entry.visit?.page ?? 0) >= 0 && entry.bookmarks.keys.allSatisfy { $0 >= 0 }
              }) else { throw JMError.message(tr("备份格式无效")) }
        return value
    }

    func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        _ = try Self.decode(data)
        return data
    }

    static func read(_ url: URL) throws -> Self {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let attrs = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, let size = attrs.fileSize,
              size <= limit else { throw JMError.message(tr("备份格式无效")) }
        return try decode(Data(contentsOf: url))
    }
}

extension AppStore {
    func transferSnapshot() throws -> LibraryTransfer {
        let p = preferences
        let shelf = pdfLibrary.arrangement
        let hidden = shelf.privateKeys ?? []
        let publicRecords = try pdfLibrary.reading.exportRecords().filter { name, _ in
            !hidden.contains(DownloadCatalog.key(filename: name) ?? "file:" + name)
        }
        return LibraryTransfer(format: "JM-Library", version: 1, platform: platform,
            authors: libraries[account]?.savedAuthors ?? [], blocked: blacklistedComicKeys,
            pinned: shelf.markedKeys(in: pdfLibrary.files).subtracting(hidden),
            collections: (shelf.collections ?? [:]).mapValues { $0.subtracting(hidden) },
            reading: publicRecords,
            options: .init(brightness: p.comicBrightnessLevel, appearance: p.appearance ?? "跟随系统",
                thumbnails: p.thumbnailPreviewEnabled == true, categorized: shelf.categorizes,
                tagBlacklist: p.tagBlacklist ?? "", titleBlacklist: p.titleBlacklist ?? "",
                language: AppLanguage.current.rawValue, rememberPage: UserDefaults.standard.bool(forKey: "pdfRememberPage"),
                concurrency: p.concurrency, hideCompleted: p.hideCompleted, hideDeleted: p.hideDeleted,
                favoritesCategorized: p.favoritesCategorized == true, recommendationsCategorized: p.recommendationsCategorized == true))
    }

    func mergeTransfer(_ incoming: LibraryTransfer, applyOptions: Bool) throws {
        guard incoming.platform == platform else { throw JMError.message(tr("请先切换到备份对应的平台。")) }
        guard !account.isEmpty || incoming.authors.isEmpty && incoming.blocked.isEmpty else {
            throw JMError.message(tr("请先登录。"))
        }
        let before = try transferSnapshot()
        let options = incoming.options
        let oldPreferences = preferences
        let oldLibrary = libraries[account]
        let oldShelf = pdfLibrary.arrangement
        try pdfLibrary.updateArrangement {
            $0.favorites.formUnion(incoming.pinned)
            $0.collections = (oldShelf.collections ?? [:]).merging(incoming.collections) { $0.union($1) }
            if applyOptions { $0.categorizes = options.categorized }
        }
        do {
            if !account.isEmpty {
                var library = oldLibrary ?? Library()
                var seen = Set(before.authors)
                library.savedAuthors = before.authors + incoming.authors.filter { seen.insert($0).inserted }
                library.dislikedComicKeys = (library.dislikedComicKeys ?? []).union(incoming.blocked)
                libraries[account] = library
            }
            if applyOptions {
                preferences.appearance = options.appearance
                preferences.comicBrightness = options.brightness
                preferences.thumbnailPreviewEnabled = options.thumbnails
                preferences.tagBlacklist = options.tagBlacklist
                preferences.titleBlacklist = options.titleBlacklist
                preferences.concurrency = options.concurrency
                preferences.hideCompleted = options.hideCompleted
                preferences.hideDeleted = options.hideDeleted
                preferences.favoritesCategorized = options.favoritesCategorized
                preferences.recommendationsCategorized = options.recommendationsCategorized
            }
            guard persist() else { throw JMError.message(tr("无法保存记录，请检查剩余存储空间。")) }
            try pdfLibrary.reading.merge(incoming.reading, files: pdfLibrary.files)
        } catch {
            libraries[account] = oldLibrary
            preferences = oldPreferences
            try? pdfLibrary.updateArrangement { $0 = oldShelf }
            persist()
            throw error
        }
        if applyOptions {
            UserDefaults.standard.set(options.rememberPage, forKey: "pdfRememberPage")
            if AppLanguage(rawValue: options.language) != nil { UserDefaults.standard.set(options.language, forKey: AppLanguage.key) }
        }
    }
}

private struct TransferDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct LibraryTransferView: View {
    @ObservedObject var store: AppStore
    @State private var document: TransferDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var selectingFolder = false
    @State private var pending: LibraryTransfer?
    @State private var message = ""
    @State private var applyOptions = true
    @State private var syncing = false
    @State private var folderName: String?
    private var syncKey: String {
        "syncFolder." + SHA256.hash(data: Data((store.platform.rawValue + ":" + store.account).utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    var body: some View {
        Form {
            Section {
                Button(tr("导出备份")) {
                    do {
                        document = TransferDocument(try store.transferSnapshot().encoded())
                        exporting = true
                    } catch { message = error.localizedDescription }
                }
                Button(tr("导入备份")) { importing = true }
                Toggle(tr("同时恢复偏好设置"), isOn: $applyOptions).settingsSwitchTint()
            } footer: {
                Text(tr("包含当前平台的收藏作者、黑名单及本地合集、置顶、阅读记录和书签。不含账号密码、登录凭据和 PDF 文件。"))
            }
            Section {
                Button(folderName ?? tr("选择 iCloud 云盘或其他文件夹")) { selectingFolder = true }
                if folderName != nil {
                    Button(tr("立即同步")) { synchronize() }.disabled(syncing)
                    Button(tr("断开同步"), role: .destructive) {
                        UserDefaults.standard.removeObject(forKey: syncKey)
                        UserDefaults.standard.removeObject(forKey: syncKey + ".name")
                        folderName = nil
                    }
                }
            } header: { Text(tr("文件夹同步")) } footer: {
                Text(tr("在两台设备选择同一文件夹，点击同步合并书库。保留本机设置和同页书签，阅读进度以较新记录为准，不同步删除。"))
            }
            if !message.isEmpty { Text(message).font(.footnote) }
        }
        .navigationTitle(tr("数据管理")).navigationBarTitleDisplayMode(.inline)
        .onAppear { folderName = UserDefaults.standard.string(forKey: syncKey + ".name") }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "JM-Library") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do { pending = try LibraryTransfer.read(result.get()) }
            catch { message = error.localizedDescription }
        }
        .alert(tr("合并到当前书库？"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { incoming in
            Button(tr("取消"), role: .cancel) {}
            Button(tr("合并")) {
                do { try store.mergeTransfer(incoming, applyOptions: applyOptions); message = tr("合并完成") }
                catch { message = error.localizedDescription }
            }
        } message: { incoming in
            Text(incoming.platform.label + " · " + String(format: tr("%ld 条阅读记录"), incoming.reading.count))
        }
        .sheet(isPresented: $selectingFolder) {
            FolderPicker(initialDirectory: DiskStore.documents, onBegin: {}, onSelected: { result in
                selectingFolder = false
                do {
                    let folder = try result.get()
                    UserDefaults.standard.set(folder.bookmark, forKey: syncKey)
                    UserDefaults.standard.set(folder.name, forKey: syncKey + ".name")
                    folderName = folder.name
                } catch { message = error.localizedDescription }
            }, onCancel: { selectingFolder = false })
        }
    }

    private func synchronize() {
        guard let bookmark = UserDefaults.standard.data(forKey: syncKey) else { return }
        let expected = syncKey
        syncing = true
        Task {
            defer { syncing = false }
            do {
                let directory = try DownloadDirectory.resolve(bookmark)
                let access = directory.startAccessingSecurityScopedResource()
                defer { if access { directory.stopAccessingSecurityScopedResource() } }
                let file = directory.appendingPathComponent("JM-Library-" + expected + ".json")
                let incoming = try await Task.detached(priority: .utility) { () throws -> LibraryTransfer? in
                    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
                    return try LibraryTransfer.read(file)
                }.value
                guard expected == syncKey else { return }
                if let incoming { try store.mergeTransfer(incoming, applyOptions: false) }
                let data = try store.transferSnapshot().encoded()
                try await Task.detached(priority: .utility) {
                    try data.write(to: file, options: .atomic)
                }.value
                message = tr("同步完成")
            } catch { message = error.localizedDescription }
        }
    }
}
