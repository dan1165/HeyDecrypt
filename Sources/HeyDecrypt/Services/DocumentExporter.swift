import UIKit

/// Presents the system "Save to Files" picker above whatever is currently on
/// screen (including a SwiftUI sheet). Uses a copy so the app keeps its library copy.
@MainActor
enum DocumentExporterPresenter {
    static func present(url: URL) {
        guard let root = topViewController() else { return }
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.allowsMultipleSelection = false
        root.present(picker, animated: true)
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
