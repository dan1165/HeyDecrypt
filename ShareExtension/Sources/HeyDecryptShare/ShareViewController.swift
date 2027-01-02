import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let doneButton = UIButton(type: .system)
    private let openButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        statusLabel.text = "Importing IPA to HeyDecrypt…"
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        spinner.startAnimating()
        doneButton.setTitle("Done", for: .normal)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.isHidden = true
        openButton.setTitle("Open HeyDecrypt", for: .normal)
        openButton.addTarget(self, action: #selector(openAppTapped), for: .touchUpInside)
        openButton.isHidden = true

        let stack = UIStackView(arrangedSubviews: [spinner, statusLabel, openButton, doneButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])

        Task { await importSharedFile() }
    }

    @objc private func doneTapped() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    @objc private func openAppTapped() {
        guard let url = URL(string: "heydecrypt://import") else { return }
        extensionContext?.open(url) { [weak self] _ in
            Task { @MainActor in
                self?.doneTapped()
            }
        }
    }

    private func showResult(_ text: String, success: Bool) {
        DispatchQueue.main.async {
            self.spinner.stopAnimating()
            self.statusLabel.text = text
            self.statusLabel.textColor = success ? .label : .systemRed
            self.openButton.isHidden = !success
            self.doneButton.isHidden = false
        }
    }

    private func importSharedFile() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            showResult("No file was shared.", success: false)
            return
        }
        var provider: NSItemProvider?
        for item in items {
            for attachment in item.attachments ?? [] {
                if attachment.hasItemConformingToTypeIdentifier("com.apple.itunes.ipa")
                    || attachment.hasItemConformingToTypeIdentifier("public.data")
                    || attachment.hasItemConformingToTypeIdentifier("public.item") {
                    provider = attachment
                    break
                }
            }
            if provider != nil { break }
        }
        guard let provider else {
            showResult("Share an IPA file to import it.", success: false)
            return
        }
        let typeID = provider.hasItemConformingToTypeIdentifier("com.apple.itunes.ipa")
            ? "com.apple.itunes.ipa"
            : (provider.hasItemConformingToTypeIdentifier("public.data") ? "public.data" : "public.item")
        do {
            let fileURL: URL = try await withCheckedThrowingContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: typeID) { url, error in
                    if let url {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: error ?? NSError(domain: "HeyDecryptShare", code: 1))
                    }
                }
            }
            guard let inbox = SharedInbox.writableInboxURL() else {
                showResult("Could not open HeyDecrypt's shared import folder. Make sure HeyDecrypt is signed with its App Group entitlement.", success: false)
                return
            }
            let originalName = provider.suggestedName ?? fileURL.lastPathComponent
            let fileName = originalName.lowercased().hasSuffix(".ipa") ? originalName : originalName + ".ipa"
            let folder = inbox.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fileURL, to: folder.appendingPathComponent(fileName))
            showResult("IPA added to HeyDecrypt. Open HeyDecrypt to decrypt it.", success: true)
        } catch {
            showResult("Could not import this file: \(error.localizedDescription)", success: false)
        }
    }
}
