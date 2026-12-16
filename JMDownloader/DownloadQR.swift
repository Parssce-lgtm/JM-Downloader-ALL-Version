import SwiftUI
import CoreImage.CIFilterBuiltins
import VisionKit
import AVFoundation
import PhotosUI

enum DownloadQR {
    static func image(_ value: String) -> UIImage? {
        // Byte-mode QR has a finite capacity. Long codes still share as text.
        guard value.utf8.count <= 2953 else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        let background = CIImage(color: .white).cropped(to: output.extent.insetBy(dx: -4, dy: -4))
        let scaled = output.composited(over: background).transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func scan(_ data: Data) throws -> String {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                         options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
            throw ComicDownloadCode.Failure.invalid
        }
        for case let qr as CIQRCodeFeature in detector.features(in: image) {
            if let value = qr.messageString, (try? ComicDownloadCode.decode(value)) != nil { return value }
        }
        throw ComicDownloadCode.Failure.invalid
    }
}

struct DownloadQRInput: View {
    let accept: (String) -> Void
    @Binding var failure: String?
    @State private var scanning = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        Button {
            Task {
                guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
                      DataScannerViewController.isAvailable else {
                    failure = tr("相机不可用，请检查权限或从相册选择。")
                    return
                }
                scanning = true
            }
        } label: { Label(tr("扫描二维码"), systemImage: "qrcode.viewfinder") }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                QRScanner { code in
                    scanning = false
                    if let code { accept(code) } else { failure = tr("无法识别下载码") }
                }
                .navigationTitle(tr("扫描二维码")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("取消")) { scanning = false } } }
            }
        }
        PhotosPicker(selection: $photo, matching: .images) {
            Label(tr("从相册识别"), systemImage: "photo")
        }.task(id: photo) {
            guard let photo else { return }
            defer { if self.photo == photo { self.photo = nil } }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw ComicDownloadCode.Failure.invalid }
                let value = try await Task.detached(priority: .userInitiated) { try DownloadQR.scan(data) }.value
                try Task.checkCancellation()
                accept(value)
            } catch { if !Task.isCancelled { failure = tr("无法识别下载码") } }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let complete: (String?) -> Void
    func makeCoordinator() -> Delegate { Delegate(complete) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                 recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        DispatchQueue.main.async {
            do { try scanner.startScanning() } catch { complete(nil) }
        }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Delegate) {
        controller.stopScanning()
    }
    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        var completion: ((String?) -> Void)?
        init(_ completion: @escaping (String?) -> Void) { self.completion = completion }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems {
                guard let value = code.payloadStringValue else { continue }
                scanner.stopScanning()
                completion?(value)
                completion = nil
                break
            }
        }
    }
}

enum DownloadCodeHistory {
    static let key = "recentDownloadCodes"
    static func save(_ code: String) {
        guard code.utf8.count <= 24_000 else { return }
        let old = UserDefaults.standard.stringArray(forKey: key) ?? []
        UserDefaults.standard.set([code] + Array(old.filter { $0 != code }.prefix(19)), forKey: key)
    }
}
