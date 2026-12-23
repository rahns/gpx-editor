import SwiftUI
import UniformTypeIdentifiers

/// Picks a file and hands over a copy of it. SwiftUI's `fileImporter` asks for the original in place, which a
/// re-signed (sideloaded) app may not be given: tapping a file then does nothing.
struct DocumentPicker: UIViewControllerRepresentable {
    /// Called with the copy, or nil if cancelled.
    let finished: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // `.item` as well: GPX has no system type, and some apps save it as plain data.
        let types = [UTType(filenameExtension: "gpx") ?? .xml, .xml, .item]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let finished: (URL?) -> Void

        init(_ finished: @escaping (URL?) -> Void) { self.finished = finished }

        func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finished(urls.first) }
        func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) { finished(nil) }
    }
}
