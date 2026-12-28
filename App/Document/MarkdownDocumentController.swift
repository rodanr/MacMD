import AppKit

/// The app's document controller: new documents start in the folder you're working in, and the Open panel
/// can create a file where it's looking.
final class MarkdownDocumentController: NSDocumentController {
    private var newFileButton: OpenPanelNewFileButton?

    /// ⌘N from a document: the new one browses the same folder, and Save suggests it.
    /// Without an open document, fall back to the last browsed folder so the sidebar isn't empty.
    override func makeUntitledDocument(ofType typeName: String) throws -> NSDocument {
        let document = try super.makeUntitledDocument(ofType: typeName)
        if let document = document as? MarkdownDocument {
            if let source = currentDocument as? MarkdownDocument {
                document.model.browsedFolder =
                    source.model.browsedFolder ?? source.fileURL?.deletingLastPathComponent()
                    ?? AppSettings.shared.lastBrowsedFolderURL
            } else {
                document.model.browsedFolder = AppSettings.shared.lastBrowsedFolderURL
            }
        }
        return document
    }

    override func beginOpenPanel(
        _ openPanel: NSOpenPanel, forTypes inTypes: [String]?, completionHandler: @escaping (Int) -> Void
    ) {
        let button = OpenPanelNewFileButton(panel: openPanel)
        newFileButton = button
        openPanel.accessoryView = button.view
        openPanel.isAccessoryViewDisclosed = true
        // Test hook (`-openPanelFolder <path>`): UI tests start the panel in a known folder instead of driving
        // its Go to Folder sheet, which is slow and timing-sensitive.
        if let path = UserDefaults.standard.string(forKey: "openPanelFolder") {
            openPanel.directoryURL = URL(filePath: path, directoryHint: .isDirectory)
        } else if let folder = (currentDocument as? MarkdownDocument)?.model.currentFolder
            ?? AppSettings.shared.lastBrowsedFolderURL
        {
            openPanel.directoryURL = folder
        }
        super.beginOpenPanel(openPanel, forTypes: inTypes) { [weak self] result in
            MainActor.assumeIsolated { self?.newFileButton = nil }
            completionHandler(result)
        }
    }
}

/// "New File Here…" under the Open panel: creates a Markdown file in the folder the panel shows and opens it.
@MainActor
private final class OpenPanelNewFileButton: NSObject {
    private weak var panel: NSOpenPanel?
    let view: NSView

    init(panel: NSOpenPanel) {
        self.panel = panel
        let button = NSButton(title: "New File Here…", target: nil, action: nil)
        let container = NSView()
        button.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            button.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
        ])
        view = container
        super.init()
        button.target = self
        button.action = #selector(createFile)
    }

    @objc private func createFile() {
        guard let panel, let folder = panel.directoryURL, let url = NewFile.askAndCreate(in: folder) else { return }
        panel.cancel(nil)
        // Opened once the panel has gone.
        Task { LinkRouter.openFile(url, browsing: folder) }
    }
}
