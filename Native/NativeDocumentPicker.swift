import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NativeDocumentPicker: UIViewControllerRepresentable {
  var contentTypes: [UTType]
  var allowsMultipleSelection: Bool
  var onCompletion: (Result<[URL], Error>) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onCompletion: onCompletion)
  }

  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
    picker.allowsMultipleSelection = allowsMultipleSelection
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {
    context.coordinator.onCompletion = onCompletion
  }

  final class Coordinator: NSObject, UIDocumentPickerDelegate {
    var onCompletion: (Result<[URL], Error>) -> Void

    init(onCompletion: @escaping (Result<[URL], Error>) -> Void) {
      self.onCompletion = onCompletion
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      onCompletion(.success(urls))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      onCompletion(.failure(CancellationError()))
    }
  }
}
