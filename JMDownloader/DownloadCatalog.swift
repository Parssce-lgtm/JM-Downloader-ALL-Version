import Foundation
import CoreGraphics

enum DownloadCatalog {
    static func key(_ comic: Comic) -> String { comic.source.rawValue + ":" + comic.id }
    static func key(filename: String) -> String? {
        let name = (filename as NSString).deletingPathExtension
        // Files may append " 2" or " (1)" when moving a duplicate PDF.
        let normalized = name.replacingOccurrences(of: "［", with: "[").replacingOccurrences(of: "］", with: "]")
        guard let close = normalized.lastIndex(of: "]"), let open = normalized[..<close].lastIndex(of: "[") else { return nil }
        let suffix = String(normalized[normalized.index(after: close)...])
        guard suffix.isEmpty || suffix.range(of: #"^\s+(?:\d+|\(\d+\))$"#, options: .regularExpression) != nil else { return nil }
        let value = String(normalized[normalized.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
        if value.lowercased().hasPrefix("jmcomic "), let id = try? Validation.numericID(String(value.dropFirst(8))) { return "jmcomic:" + id }
        if value.lowercased().hasPrefix("picacg "), let id = try? PicaAPI.comicID(String(value.dropFirst(7)).lowercased()) { return "picacg:" + id }
        if value.count == 24, let id = try? PicaAPI.comicID(value), value.contains(where: { $0.isLetter }) { return "picacg:" + id }
        if let id = try? Validation.numericID(value) { return "jmcomic:" + id }
        return nil
    }
    static func scan(bookmark: Data?) async throws -> Set<String> {
        let result = try await scanAll(bookmark: bookmark)
        if let warning = result.warning { throw JMError.message(warning) }
        return result.keys
    }
    struct ScanResult: Sendable {
        let keys: Set<String>
        let items: [DownloadUsageItem]
        let warning: String?

        init(files: [String: DownloadUsageItem], warning: String?) {
            keys = Set(files.values.compactMap(\.comicKey))
            var grouped = [String: DownloadUsageItem]()
            for file in files.values {
                if var previous = grouped[file.id] {
                    previous.bytes += file.bytes
                    grouped[file.id] = previous
                } else {
                    grouped[file.id] = file
                }
            }
            items = grouped.values.sorted {
                if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                return $0.id < $1.id
            }
            self.warning = warning
        }
    }
    static func scanAll(bookmark: Data?, defaultDirectory: URL = DiskStore.documents) async throws -> ScanResult {
        try await Task.detached(priority: .utility) {
            var found = try inspect(defaultDirectory, bookmark: nil)
            var scoped = false
            var directory: URL?
            defer { if scoped { directory?.stopAccessingSecurityScopedResource() } }
            if let bookmark {
                do {
                    let selected = try DownloadDirectory.resolve(bookmark)
                    directory = selected
                    if selected.resolvingSymlinksInPath() != defaultDirectory.resolvingSymlinksInPath() {
                        scoped = selected.startAccessingSecurityScopedResource()
                        guard scoped || DownloadDirectory.isAppDirectory(selected) else { throw JMError.message("所选目录需要重新授权；默认目录已完成扫描。") }
                        found.merge(try inspect(selected, bookmark: bookmark), uniquingKeysWith: { first, _ in first })
                    }
                } catch { return ScanResult(files: found, warning: tr("所选目录未能扫描，请重新授权；默认目录的扫描结果已保留。")) }
            }
            return ScanResult(files: found, warning: nil)
        }.value
    }
    static func scanDirectory(_ directory: URL) throws -> Set<String> {
        Set(try inspect(directory, bookmark: nil).values.compactMap(\.comicKey))
    }
    private static func inspect(_ directory: URL, bookmark: Data?) throws -> [String: DownloadUsageItem] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [:] }
        var failure: Error?
        guard let files = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in failure = error; return false }) else {
            throw JMError.message(tr("无法读取下载目录。"))
        }
        var result = [String: DownloadUsageItem]()
        for case let file as URL in files {
            try Task.checkCancellation()
            guard file.pathExtension.lowercased() == "pdf" else { continue }
            let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  let pdf = CGPDFDocument(file as CFURL), pdf.numberOfPages > 0 else { continue }
            let path = file.resolvingSymlinksInPath().standardizedFileURL.path
            let comicKey = key(filename: file.lastPathComponent)
            let name = file.deletingPathExtension().lastPathComponent
            let title = comicKey.flatMap { _ in name.lastIndex(where: { $0 == "[" || $0 == "［" }) }
                .map { String(name[..<$0]).trimmingCharacters(in: .whitespaces) } ?? name
            result[path] = DownloadUsageItem(id: comicKey ?? path, comicKey: comicKey, file: file,
                title: title.isEmpty ? name : title, bookmark: bookmark, modified: attributes.contentModificationDate,
                bytes: Int64(attributes.fileSize ?? 0))
        }
        if let failure { throw failure }
        return result
    }
}
