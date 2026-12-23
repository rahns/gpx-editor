import SwiftUI
import UniformTypeIdentifiers

/// Picks a file and hands over a copy of it. SwiftUI's `fileImporter` asks for the original in place, which a
/// re-signed (sideloaded) app may not be given: tapping a file then does nothing.
struct DocumentPicker: UIViewControllerRepresentable {
    // `.item` as well: GPX has no system type, and some apps save it as plain data.
    var types = [UTType(filenameExtension: "gpx") ?? .xml, .xml, .item]
    static let projects = [UTType(filenameExtension: Project.fileExtension) ?? .item, .item]
    /// Called with the copy, or nil if cancelled.
    let finished: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        DocumentPicker.Coordinator.current = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        /// The picker doesn't hold on to it, and SwiftUI lets go once the sheet closes, which can be before the file is handed over.
        @MainActor static var current: Coordinator?
        private let finished: (URL?) -> Void

        init(_ finished: @escaping (URL?) -> Void) { self.finished = finished }

        func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finished(urls.first) }
        func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) { finished(nil) }
    }
}

/// Asks where to put a copy of a file, and under which name.
struct DocumentSaver: UIViewControllerRepresentable {
    let file: URL
    /// Called with where it went, or nil if cancelled.
    let finished: (URL?) -> Void

    func makeCoordinator() -> DocumentPicker.Coordinator { DocumentPicker.Coordinator(finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        DocumentPicker.Coordinator.current = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}
}
