// Temporary-build diagnostic: inspect native control interaction without
// installing gesture recognizers or custom drawing into the application.
import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

let args = CommandLine.arguments
if args.count != 5 { fatalError("Expected video, start timestamp, test log, output directory") }
let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let start = Double(try String(contentsOfFile: args[2]).trimmingCharacters(in: .whitespacesAndNewlines))!
let log = try String(contentsOfFile: args[3])
let output = URL(fileURLWithPath: args[4], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let regex = try NSRegularExpression(pattern: "CONTROL_CAPTURE ([a-z0-9-]+) ([0-9]+\\.[0-9]+) ([0-9]+)")
let generator = AVAssetImageGenerator(asset: asset)
generator.appliesPreferredTrackTransform = true
generator.maximumSize = CGSize(width: 660, height: 1600)
generator.requestedTimeToleranceBefore = .zero
generator.requestedTimeToleranceAfter = .zero
var written = 0
for match in regex.matches(in: log, range: NSRange(log.startIndex..., in: log)) {
    func field(_ index: Int) -> String { String(log[Range(match.range(at: index), in: log)!]) }
    let name = field(1), timestamp = Double(field(2))!, duration = Int(field(3))!
    let frameRate = name.hasPrefix("pdf-category") ? 30 : 4
    for index in 0..<(duration * frameRate + frameRate) {
        let second = max(0, timestamp - start - 0.75 + Double(index) / Double(frameRate))
        do {
            let full = try generator.copyCGImage(at: CMTime(seconds: second, preferredTimescale: 600), actualTime: nil)
            let image = (name.hasPrefix("pdf") || name.hasPrefix("searching")) ? full : (full.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(full.width), height: CGFloat(min(full.height, 780)))) ?? full)
            let url = output.appendingPathComponent(String(format: "%@-%03d.png", name, index))
            if let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                if CGImageDestinationFinalize(destination) { written += 1 }
            }
        } catch { print("Frame unavailable at \(second): \(error)") }
    }
}
print("Exported \(written) native-control diagnostic frames")
