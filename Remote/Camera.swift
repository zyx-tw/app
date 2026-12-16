import AVFoundation
import SwiftUI

/// The system's own camera, for one photo: it goes to the message being written, never to Photos or a log.
/// It works in front only: iOS stops every camera in the background.
struct Camera: UIViewControllerRepresentable {
    /// The photo, once the person keeps it; nil when they cancel.
    let done: (UIImage?) -> Void

    /// Whether the camera may open, after asking once; `problem` gets one sentence when it may not.
    static func allowed(problem: (String) -> Void) async -> Bool {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            problem("相機現在不能用，請再試一次")
            return false
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            // The system's question says it all: a no needs no second message.
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            problem("相機沒有打開：到「設定」的 Kilo 裡打開")
            return false
        }
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        // Photos only, the picker's default media type: a video would ask for the microphone too.
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let done: (UIImage?) -> Void

        init(done: @escaping (UIImage?) -> Void) { self.done = done }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
