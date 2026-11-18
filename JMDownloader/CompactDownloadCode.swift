import Foundation
import CryptoKit

enum CompactDownloadCode {
    static func encode(_ comics: [Comic]) throws -> String {
        let numbers = try Set(comics.filter { $0.source == .jmcomic }.map { comic -> UInt64 in
            guard let number = UInt64(comic.id), number > 0 else { throw ComicDownloadCode.Failure.missingSource }
            return number
        }).sorted()
        let identifiers = Set(comics.filter { $0.source == .picacg }.map { $0.id.lowercased() }).sorted()
        var bytes: [UInt8] = []
        append(UInt64(numbers.count), to: &bytes)
        var previousNumber: UInt64 = 0
        for number in numbers {
            append(number - previousNumber, to: &bytes)
            previousNumber = number
        }
        append(UInt64(identifiers.count), to: &bytes)
        var previousID: [UInt8] = []
        for identifier in identifiers {
            let characters = Array(identifier)
            guard characters.count == 24 else { throw ComicDownloadCode.Failure.missingSource }
            var current: [UInt8] = []
            for index in stride(from: 0, to: 24, by: 2) {
                guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else { throw ComicDownloadCode.Failure.missingSource }
                current.append(byte)
            }
            let prefix = zip(previousID, current).prefix { pair in pair.0 == pair.1 }.count
            bytes.append(UInt8(prefix))
            bytes.append(contentsOf: current.dropFirst(prefix))
            previousID = current
        }
        bytes.append(contentsOf: SHA256.hash(data: Data(bytes)).prefix(4))
        let encoded = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "JM2." + encoded
    }

    static func decode(_ code: String) throws -> [Comic] {
        var encoded = String(code.dropFirst(4)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded), data.count >= 6 else { throw ComicDownloadCode.Failure.invalid }
        let payload = data.dropLast(4)
        guard Array(SHA256.hash(data: payload).prefix(4)) == Array(data.suffix(4)) else { throw ComicDownloadCode.Failure.invalid }
        var reader = Reader(bytes: Array(payload))
        let numberCount = try reader.count()
        var comics: [Comic] = []
        var previousNumber: UInt64 = 0
        for _ in 0..<numberCount {
            let delta = try reader.number()
            let (number, overflow) = previousNumber.addingReportingOverflow(delta)
            guard delta > 0, !overflow else { throw ComicDownloadCode.Failure.invalid }
            comics.append(comic(String(number), platform: .jmcomic))
            previousNumber = number
        }
        let identifierCount = try reader.count()
        guard (1...ComicDownloadCode.maximumItems).contains(numberCount + identifierCount) else { throw ComicDownloadCode.Failure.invalid }
        var previousID: [UInt8] = []
        for _ in 0..<identifierCount {
            let prefix = Int(try reader.byte())
            guard prefix <= previousID.count, prefix < 12 else { throw ComicDownloadCode.Failure.invalid }
            var current = Array(previousID.prefix(prefix))
            for _ in prefix..<12 { current.append(try reader.byte()) }
            guard previousID.isEmpty || previousID.lexicographicallyPrecedes(current) else { throw ComicDownloadCode.Failure.invalid }
            comics.append(comic(current.map { String(format: "%02x", $0) }.joined(), platform: .picacg))
            previousID = current
        }
        guard reader.offset == reader.bytes.count else { throw ComicDownloadCode.Failure.invalid }
        return comics
    }

    private static func comic(_ identifier: String, platform: ComicPlatform) -> Comic {
        Comic(id: identifier, title: platform.label + " " + identifier, platform: platform, needsDownloadMetadata: true)
    }

    private static func append(_ number: UInt64, to bytes: inout [UInt8]) {
        var remaining = number
        repeat {
            let byte = UInt8(remaining & 127)
            remaining >>= 7
            bytes.append(remaining == 0 ? byte : byte | 128)
        } while remaining != 0
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0
        mutating func byte() throws -> UInt8 {
            guard offset < bytes.count else { throw ComicDownloadCode.Failure.invalid }
            defer { offset += 1 }
            return bytes[offset]
        }
        mutating func number() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                let current = try byte()
                guard shift < 63 || current <= 1 else { throw ComicDownloadCode.Failure.invalid }
                value |= UInt64(current & 127) << shift
                if current < 128 { return value }
            }
            throw ComicDownloadCode.Failure.invalid
        }
        mutating func count() throws -> Int {
            let value = try number()
            guard value <= UInt64(ComicDownloadCode.maximumItems) else { throw ComicDownloadCode.Failure.invalid }
            return Int(value)
        }
    }
}
