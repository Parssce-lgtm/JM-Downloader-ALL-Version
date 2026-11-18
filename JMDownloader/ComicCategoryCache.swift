import Foundation

struct ComicCategory: Identifiable {
    let id: String
    let title: String
    let comics: [Comic]
}

@MainActor final class ComicCategoryCache {
    private var previous: [Comic] = []
    private var memberships: [String: String] = [:]
    private var groups: [ComicCategory] = []

    func value(for comics: [Comic]) -> [ComicCategory] {
        guard previous != comics else { return groups }
        previous = comics
        var seen = Set<String>()
        let unique = comics.filter { seen.insert(DownloadCatalog.key($0)).inserted }
        var tagsByComic: [String: Set<String>] = [:]
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for comic in unique {
            var tags = Set<String>()
            for tag in comic.tags.sorted() {
                let key = ComicSearchQuery.normalizedTag(tag)
                if PDFShelfArrangement.isCategoryTag(key) {
                    tags.insert(key)
                    names[key] = names[key] ?? tag.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            tagsByComic[DownloadCatalog.key(comic)] = tags
            for tag in tags { counts[tag, default: 0] += 1 }
        }
        memberships = memberships.filter { seen.contains($0.key) }
        var items: [String: [Comic]] = [:]
        for comic in unique {
            let key = DownloadCatalog.key(comic)
            let tags = tagsByComic[key] ?? []
            let category: String
            if let saved = memberships[key], tags.contains(saved) { category = saved }
            else {
                category = tags.sorted {
                    let left = counts[$0, default: 0], right = counts[$1, default: 0]
                    return left == right ? $0 < $1 : left > right
                }.first ?? ""
            }
            memberships[key] = category
            items[category, default: []].append(comic)
        }
        groups = items.keys.sorted { left, right in
            if left.isEmpty { return false }
            if right.isEmpty { return true }
            return left < right
        }.map { key in
            ComicCategory(id: key.isEmpty ? "other" : "tag:" + key,
                title: key.isEmpty ? "未分类" : (names[key] ?? key), comics: items[key] ?? [])
        }
        return groups
    }
}
