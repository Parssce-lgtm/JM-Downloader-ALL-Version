import Foundation
import Combine

struct ComicBlacklistEntry: Identifiable {
    let id: String
    var comic: Comic?
    var localRecords: [LocalPDFExclusion] = []
    var title: String { comic?.title ?? localRecords.first?.title ?? "漫画" }
    var reference: String { comic?.reference ?? localRecords.first?.reference ?? tr("本地 PDF") }
    var cover: Data? { localRecords.compactMap(\.cover).first }
}

extension LocalPDFExclusion {
    // Old local records retained a platform reference even before comic metadata
    // was stored. Resolve it so imported and online copies share one list entry.
    var resolvedComic: Comic? {
        for platform in ComicPlatform.allCases where reference.hasPrefix(platform.label + " ") {
            let id = String(reference.dropFirst(platform.label.count + 1))
            guard !id.isEmpty else { continue }
            return Comic(id: id, title: title, tags: tags, platform: platform)
        }
        return nil
    }
    var blacklistKey: String { resolvedComic.map(DownloadCatalog.key) ?? "file:" + filename }
}

extension LocalPDF {
    var comic: Comic? {
        guard let platform, !comicID.isEmpty else { return nil }
        return Comic(id: comicID, title: title, tags: tags, platform: platform)
    }
}

extension AppStore {
    var blacklistedComicKeys: Set<String> { blacklistedComicKeys(owner: account) }
    func blacklistedComicKeys(owner: String) -> Set<String> {
        let library = libraries[owner] ?? Library()
        return Set(library.excluded.map(DownloadCatalog.key))
            .union(library.hiddenComicKeys ?? [])
            .union(library.dislikedComicKeys ?? [])
            .union(pdfLibrary.exclusions.map(\.blacklistKey))
    }
    func isComicBlacklisted(_ comic: Comic) -> Bool { blacklistedComicKeys.contains(DownloadCatalog.key(comic)) }

    var blacklistEntries: [ComicBlacklistEntry] {
        var result: [ComicBlacklistEntry] = []
        var indexes: [String: Int] = [:]
        for comic in restrictedComics {
            let key = DownloadCatalog.key(comic)
            guard indexes[key] == nil else { continue }
            indexes[key] = result.count
            result.append(ComicBlacklistEntry(id: key, comic: comic))
        }
        for key in (libraries[account]?.dislikedComicKeys ?? []).sorted() where indexes[key] == nil {
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let platform = ComicPlatform(rawValue: String(parts[0])) else { continue }
            indexes[key] = result.count
            result.append(ComicBlacklistEntry(id: key, comic: Comic(id: String(parts[1]), title: tr("已加入黑名单的漫画"), platform: platform)))
        }
        for record in pdfLibrary.exclusions {
            let key = record.blacklistKey
            if let index = indexes[key] { result[index].localRecords.append(record) }
            else {
                indexes[key] = result.count
                result.append(ComicBlacklistEntry(id: key, comic: record.resolvedComic, localRecords: [record]))
            }
        }
        return result
    }

    func addToBlacklist(_ comics: [Comic], forAccount owner: String? = nil) {
        // Retain the old fields for lossless upgrades. The combined key set is
        // now the single restriction used by both feeds and automatic downloads.
        exclude(comics, forAccount: owner)
        let keys = Set(comics.map(DownloadCatalog.key))
        pendingDislikedComics.removeAll { keys.contains(DownloadCatalog.key($0)) }
        for file in pdfLibrary.files where keys.contains(file.comicKey) {
            do { try pdfLibrary.block(file, cover: nil) } catch { report(error) }
        }
    }

    func addPDFToBlacklist(_ file: LocalPDF, cover: Data?) throws {
        try pdfLibrary.block(file, cover: cover)
        if let comic = file.comic { addToBlacklist([comic]) }
    }

    func removeFromBlacklist(_ entry: ComicBlacklistEntry) throws {
        // Restore all local duplicates, but never restore a deleted source file.
        for record in entry.localRecords { try pdfLibrary.restore(record.id) }
        if let comic = entry.comic { removeRestrictions(comic) }
        restoreCachedRecommendationsAfterBlacklistChange()
        pdfLibrary.objectWillChange.send()
    }
}
