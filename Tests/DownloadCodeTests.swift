import XCTest
import CryptoKit
@testable import JMDownloader

final class DownloadCodeTests: XCTestCase {
    private struct Vector: Decodable {
        let name: String
        let success: Bool
        let input: [String]?
        let rangeEnd: Int?
        let code: String?
        let canonicalCode: String?
        let expected: [String]?
        let count: Int?
        let titles: [String]?
    }

    func testSharedProtocolVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DownloadCodeVectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
        XCTAssertFalse(vectors.isEmpty)
        for vector in vectors {
            do { try check(vector) }
            catch { XCTFail("\(vector.name): \(error)") }
        }
    }

    private func check(_ v: Vector) throws {
        let range = (0..<(v.rangeEnd ?? 0)).map { "jmcomic:\($0 + 1)" }
        if let input = v.input {
            let comics = try (range + input).map { key -> Comic in
                let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let platform = try XCTUnwrap(ComicPlatform(rawValue: String(parts[0])))
                return Comic(id: String(parts[1]), title: key, platform: platform)
            }
            if !v.success {
                XCTAssertThrowsError(try ComicDownloadCode.share(comics: comics), v.name)
                return
            }
            var permuted = comics.reversed().map { Comic(id: $0.id, title: "renamed", platform: $0.source) }
            permuted.append(try XCTUnwrap(comics.first))
            for rows in [comics, permuted] {
                let share = try ComicDownloadCode.share(comics: rows)
                XCTAssertEqual(share.code, v.code, v.name)
                XCTAssertEqual(share.count, v.count, v.name)
            }
        }
        let code = try XCTUnwrap(v.code)
        if !v.success {
            XCTAssertThrowsError(try ComicDownloadCode.decode(code), v.name)
            return
        }
        let decoded = try ComicDownloadCode.decode(code)
        XCTAssertEqual(decoded.count, v.count, v.name)
        XCTAssertEqual(decoded.map(DownloadCatalog.key), range + (v.expected ?? []), v.name)
        if let titles = v.titles {
            XCTAssertEqual(decoded.map { Array($0.title.utf8) }, titles.map { Array($0.utf8) }, v.name)
        }
        let reshared = try ComicDownloadCode.share(comics: decoded)
        XCTAssertEqual(reshared.code, v.canonicalCode ?? code, v.name)
        XCTAssertEqual(reshared.count, decoded.count, v.name)
    }

    func testLimitUsesOriginalUTF8Bytes() throws {
        let code = "JM2.AQEAn0Ssag"
        let full = String(repeating: "\u{00a0}", count: (ComicDownloadCode.maximumLength - code.utf8.count) / 2) + code
        XCTAssertEqual(try ComicDownloadCode.decode(full).first?.id, "1")
        XCTAssertThrowsError(try ComicDownloadCode.decode(full + " "))
    }

    func testImportFiltersCanonicalKeysAndResumesOriginalTask() throws {
        func jm(_ id: String) -> Comic { Comic(id: id, title: "sample") }
        let pica = Comic(id: "584A00FF0000000000000001", title: "p", platform: .picacg)
        let rows = (1...9).map { jm(String($0)) } + [jm("08"), pica]
        let code = try ComicDownloadCode.share(comics: rows).code
        let jobs = [
            DownloadJob(owner: "test", comic: jm("002"), state: .exporting),
            DownloadJob(owner: "test", comic: jm("02"), state: .failed),
            DownloadJob(owner: "test", comic: jm("005"), state: .paused),
            DownloadJob(owner: "other", comic: jm("008"))
        ]
        let file = try XCTUnwrap(DownloadCatalog.key(filename: "fixture [JMComic 01].pdf"))
        let plan = try ComicDownloadCode.planImport(
            code, enabled: true, scanning: false, downloadedKeys: [file, DownloadCatalog.key(pica)], jobs: jobs,
            account: { $0 == .jmcomic ? "test" : nil }, blacklist: { _ in ["jmcomic:003", "jmcomic:006"] },
            known: { _ in [Comic(id: "004", title: "test", tags: ["filtered"])] },
            blocked: { $0.tags.contains("filtered") })
        XCTAssertEqual(plan.downloaded, 2)
        XCTAssertEqual(plan.running, 2)
        XCTAssertEqual(plan.blocked, 3)
        XCTAssertEqual(plan.queued["test"]?.map(\.id), ["005", "7", "9"])
    }

    func testImportRejectsInvalidOrMissingAccountsBeforeEnqueue() throws {
        let code = try ComicDownloadCode.share(comics: [
            Comic(id: "1", title: ""), Comic(id: String(repeating: "aa", count: 12), title: "", platform: .picacg)
        ]).code
        func plan(_ input: String, enabled: Bool = true, scanning: Bool = false) throws -> ComicDownloadCode.ImportPlan {
            try ComicDownloadCode.planImport(input, enabled: enabled, scanning: scanning, downloadedKeys: [],
                jobs: [], account: { source in
                    if !enabled || scanning || input != code { XCTFail("Unexpected account lookup") }
                    return source == .jmcomic ? "test" : nil
                }, blacklist: { _ in [] }, known: { _ in [] }, blocked: { _ in false })
        }
        XCTAssertThrowsError(try plan(code)) { XCTAssertTrue($0.localizedDescription.contains("PicACG")) }
        XCTAssertThrowsError(try plan(code, enabled: false))
        XCTAssertThrowsError(try plan(code, scanning: true))
        XCTAssertThrowsError(try plan(String(code.dropLast(2))))
    }

    @MainActor func testImportEntryPointDoesNotChangeQueueOnErrorOrDuplicate() throws {
        let store = AppStore(inMemory: true)
        let code = "JM2.AQEAn0Ssag"
        store.preferences.downloadCodeEnabled = false
        XCTAssertThrowsError(try store.importDownloadCode(code))
        store.preferences.downloadCodeEnabled = true
        XCTAssertThrowsError(try store.importDownloadCode("JM2.invalid"))
        XCTAssertThrowsError(try store.importDownloadCode(code))
        XCTAssertTrue(store.jobs.isEmpty)
        store.downloadedFiles = ["jmcomic:0001"]
        _ = try store.importDownloadCode(code)
        XCTAssertTrue(store.jobs.isEmpty)
        store.downloadedFiles = []
        let job = DownloadJob(owner: "fixture", comic: Comic(id: "01", title: "fixture"))
        store.jobs = [job]
        _ = try store.importDownloadCode(code)
        XCTAssertEqual(store.jobs.map(\.id), [job.id])
    }

    func testNumericAliasesDoNotConsumeCapacity() throws {
        let aliases = ["1", "01", "0001"].map { Comic(id: $0, title: $0) }
        let share = try ComicDownloadCode.share(comics: aliases)
        XCTAssertEqual(share.code, "JM2.AQEAn0Ssag")
        XCTAssertEqual(share.count, 1)
        XCTAssertEqual(try ComicDownloadCode.decode(share.code).count, share.count)
        let full = (1...1000).map { Comic(id: String($0), title: "") }
        XCTAssertEqual(try ComicDownloadCode.share(comics: full + aliases).count, 1000)
        XCTAssertThrowsError(try ComicDownloadCode.share(comics: full + [Comic(id: "1001", title: "")]))
    }

    func testCompactCodeLengthAndRoundTrip() throws {
        let comics = [123448, 234567, 345678, 456789, 567890, 678901, 789012, 890123, 901234].map {
            Comic(id: String($0), title: "标题不会增加下载码长度")
        }
        let share = try ComicDownloadCode.share(comics: comics)
        XCTAssertLessThanOrEqual(share.code.count, 50)
        XCTAssertEqual(try ComicDownloadCode.decode(share.code).map(\.id), comics.map(\.id))
        XCTAssertEqual(share.code, try ComicDownloadCode.share(comics: Array(comics.reversed()) + comics).code)
        XCTAssertTrue(try ComicDownloadCode.decode(share.code).allSatisfy { $0.needsDownloadMetadata == true })
    }

    func testMixedPlatformAndLargeCollection() throws {
        let pica = ["584a00ff0000000000000001", "684a00ff0000000000000002"].map {
            Comic(id: $0, title: "PicACG", platform: .picacg)
        }
        XCTAssertLessThanOrEqual(try ComicDownloadCode.share(comics: pica).code.count, 50)
        let comics = (1...998).map { Comic(id: String($0), title: "漫画") } + pica
        let share = try ComicDownloadCode.share(comics: comics)
        XCTAssertEqual(Set(try ComicDownloadCode.decode(share.code).map(DownloadCatalog.key)), Set(comics.map(DownloadCatalog.key)))
        XCTAssertThrowsError(try ComicDownloadCode.share(comics: comics + [Comic(id: "999", title: "超出数量")]))
    }

    func testRejectsDamagedAndMalformedCodes() throws {
        let code = try ComicDownloadCode.share(comics: [Comic(id: "123456", title: "漫画")]).code
        XCTAssertThrowsError(try ComicDownloadCode.decode(String(code.dropLast())))
        XCTAssertThrowsError(try ComicDownloadCode.decode("JM2.invalid"))
        let malformed = Data([1] + Array(repeating: UInt8(255), count: 10) + [0])
        let signed = malformed + Data(SHA256.hash(data: malformed).prefix(4))
        XCTAssertThrowsError(try ComicDownloadCode.decode("JM2." + signed.base64EncodedString()))
        XCTAssertEqual(try ComicDownloadCode.decode(" \n" + code + "\n").first?.id, "123456")
    }

    func testLegacyCodeStillImports() throws {
        let payload = Data(#"{"version":1,"nonce":"00000000-0000-0000-0000-000000000001","comics":[{"platform":"jmcomic","id":"123448","title":"旧下载码"}]}"#.utf8)
        let checksum = SHA256.hash(data: payload).prefix(16).map { String(format: "%02x", $0) }.joined()
        let code = "JMDL1." + payload.base64EncodedString() + "." + checksum
        let comics = try ComicDownloadCode.decode(code)
        XCTAssertEqual(comics.first?.id, "123448")
        XCTAssertEqual(comics.first?.title, "旧下载码")
    }

    @MainActor func testCategoryStateSurvivesRefreshAndRejectsRapidTaps() async {
        let library = LocalPDFLibraryState()
        let now = Date()
        XCTAssertTrue(library.toggleCategory("other", now: now))
        XCTAssertTrue(library.expandedCategories.contains("other"))
        XCTAssertFalse(library.toggleCategory("other", now: now.addingTimeInterval(0.1)))
        library.updateFiles([])
        await library.prepareCategories(for: [])
        XCTAssertTrue(library.expandedCategories.contains("other"))
        XCTAssertFalse(library.toggleCategory("other", now: now.addingTimeInterval(0.2)))
        XCTAssertTrue(library.toggleCategory("other", now: now.addingTimeInterval(0.5)))
        XCTAssertFalse(library.expandedCategories.contains("other"))
    }
}
