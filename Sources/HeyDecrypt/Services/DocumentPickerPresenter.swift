import UIKit
import UniformTypeIdentifiers

/// Presents a real UIKit document picker above whatever is currently on screen.
/// SwiftUI's `.fileImporter` was unreliable on device for dynamically-typed
/// `.ipa` files; `UIDocumentPickerViewController` with `asCopy: true` always
/// opens Files and copies the chosen file into the app's temporary directory,
/// so no security-scoped access is needed afterwards.
@MainActor
final class DocumentPickerPresenter: NSObject, UIDocumentPickerDelegate {
    static let shared = DocumentPickerPresenter()

    private var completion: ((URL?) -> Void)?
    private var isPresenting = false

    private override init() {
        super.init()
    }

    func presentIPAPicker(onPick: @escaping (URL?) -> Void) {
        guard !isPresenting else { return }
        guard let top = Self.topViewController() else {
            onPick(nil)
            return
        }
        completion = onPick
        isPresenting = true

        // `.data` makes every file selectable; the app validates the `.ipa`
        // extension and contents after selection. This avoids dynamic UTType
        // registration problems where `.ipa` files appear greyed out.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.data], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let callback = completion
        completion = nil
        isPresenting = false
        callback?(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let callback = completion
        completion = nil
        isPresenting = false
        callback?(nil)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let window = active?.windows.first(where: { $0.isKeyWindow }) ?? active?.windows.first,
              let root = window.rootViewController else {
            return nil
        }
        var top = root
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
