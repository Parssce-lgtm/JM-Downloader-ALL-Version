import XCTest
import CryptoKit
@testable import JMDownloader

final class DownloadCodeTests: XCTestCase {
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
