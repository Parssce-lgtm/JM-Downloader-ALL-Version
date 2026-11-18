import SwiftUI
import UIKit

struct PDFShareRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct PDFShareSheet: UIViewControllerRepresentable {
    let request: PDFShareRequest
    let completion: (Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: request.urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, error in
            DispatchQueue.main.async { completion(error) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
