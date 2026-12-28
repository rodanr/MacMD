import AppKit
import MacMDKit
import SwiftUI

@main
enum MacMDMain {
    static func main() {
        let app = NSApplication.shared
        // The first document controller created becomes the shared one.
        _ = MarkdownDocumentController()
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let settings = AppSettings.shared
    private var settingsWindow: NSWindow?
    private var isRestoringSession = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NSWindow.allowsAutomaticWindowTabbing = true
        settings.applyAppearance()
    }

    func applicationWillTerminate(_ notification: Notification) {
        saveReadingPositions()
        saveSessionState()
    }

    func applicationDidResignActive(_ notification: Notification) {
        saveReadingPositions()
        saveSessionState()
    }

    /// Saves where every open file is being read, then writes them out (a crash or force quit loses little).
    private func saveReadingPositions() {
        for case let document as MarkdownDocument in NSDocumentController.shared.documents {
            document.model.saveReadingPosition()
        }
        settings.saveReadingPositions()
    }

    /// Saves the open documents and active window so relaunching can pick up where you left off.
    private func saveSessionState() {
        guard !isRestoringSession else { return }
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? MarkdownDocument }
        let openDocs = documents.compactMap { doc -> SessionState.OpenDocument? in
            guard let url = doc.fileURL else { return nil }
            let folder = doc.model.browsedFolder.map(FileNavigation.realPath)
            return SessionState.OpenDocument(filePath: FileNavigation.realPath(url), browsedFolderPath: folder)
        }
        let activePath = (NSDocumentController.shared.currentDocument as? MarkdownDocument)?.fileURL
            .map(FileNavigation.realPath)
        let lastFolder =
            (NSDocumentController.shared.currentDocument as? MarkdownDocument)?.model.browsedFolder
            .map(FileNavigation.realPath) ?? settings.lastBrowsedFolderPath
        settings.saveSession(
            SessionState(
                documents: openDocs,
                activeFilePath: activePath,
                lastBrowsedFolderPath: lastFolder.isEmpty ? nil : lastFolder
            )
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !Self.filesFromCommandLine.isEmpty || !Self.foldersFromCommandLine.isEmpty {
            openFromCommandLine()
            return
        }
        // Only restore our saved session if macOS didn't already restore documents for us.
        if settings.reopenLastSession && NSDocumentController.shared.documents.isEmpty {
            restorePreviousSession()
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if !Self.filesFromCommandLine.isEmpty || !Self.foldersFromCommandLine.isEmpty { return false }
        if settings.reopenLastSession && !restorableSessionDocuments().isEmpty { return false }
        return true
    }

    private func restorableSessionDocuments() -> [SessionState.OpenDocument] {
        settings.sessionState.existingDocuments(
            fileExists: { path in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
            },
            directoryExists: { path in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            }
        )
    }

    private func restorePreviousSession() {
        let docs = restorableSessionDocuments()
        guard !docs.isEmpty else { return }
        isRestoringSession = true
        let activePath = settings.sessionState.activeFilePath
        let ordered = docs.filter { $0.filePath != activePath } + docs.filter { $0.filePath == activePath }
        for entry in ordered {
            let fileURL = URL(filePath: entry.filePath)
            let folderURL = entry.browsedFolderPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
            LinkRouter.openFile(fileURL, browsing: folderURL)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.isRestoringSession = false
        }
    }

    /// `MacMD notes.md` opens the file and `MacMD ./docs` opens the folder in the Files sidebar.
    private func openFromCommandLine() {
        let folder = Self.foldersFromCommandLine.first
        if !Self.filesFromCommandLine.isEmpty {
            for url in Self.filesFromCommandLine {
                LinkRouter.openFile(url, browsing: folder)
            }
        } else if let folder {
            openFolderWindow(folder)
        }
    }

    private func openFolderWindow(_ folder: URL) {
        if let doc = NSDocumentController.shared.currentDocument as? MarkdownDocument {
            doc.model.browsedFolder = folder
            doc.model.sidebarTab = .files
            doc.model.sidebarVisibility = .all
            return
        }
        if let doc = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? MarkdownDocument {
            doc.model.browsedFolder = folder
            doc.model.sidebarTab = .files
            doc.model.sidebarVisibility = .all
        }
    }

    /// Existing files named on the command line; `-key value` settings and folders are not documents.
    private static var filesFromCommandLine: [URL] {
        LaunchArguments.filePaths(in: CommandLine.arguments.dropFirst()).compactMap { path in
            let url = URL(filePath: path).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue
            else { return nil }
            return url
        }
    }

    /// Existing folders named on the command line, e.g. `MacMD ./docs`.
    private static var foldersFromCommandLine: [URL] {
        LaunchArguments.filePaths(in: CommandLine.arguments.dropFirst()).compactMap { path in
            let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue
            else { return nil }
            return url
        }
    }

    // MARK: Actions

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            // The form scrolls, so the window may be shorter than its content: it must fit small screens.
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = "Settings"
            window.styleMask = [.titled, .closable, .resizable]
            // The form's full height, measured unconstrained.
            let ideal = NSHostingView(rootView: SettingsView().fixedSize(horizontal: false, vertical: true)).fittingSize
            let available = (NSScreen.main?.visibleFrame.height ?? ideal.height) - 60
            window.setContentSize(NSSize(width: ideal.width, height: min(ideal.height, available)))
            window.contentMaxSize = NSSize(width: ideal.width, height: ideal.height)
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(sender)
    }

    @objc func showAbout(_ sender: Any?) {
        AboutWindowController.shared.showWindow(sender)
    }

    /// File → New File in Folder…: next to the current document, or in a folder you pick.
    @objc func newFileInFolder(_ sender: Any?) {
        let model = (NSDocumentController.shared.currentDocument as? MarkdownDocument)?.model
        if let model, let folder = model.currentFolder {
            FileActions.newFile(in: folder, model: model)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose the folder for the new Markdown file."
        panel.directoryURL = settings.lastBrowsedFolderURL
        if panel.runModal() == .OK, let folder = panel.url { NewFile.create(in: folder) }
    }

    /// File → Open Folder…: browse a folder in the Files sidebar.
    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Browse"
        panel.message = "Choose a folder to browse its Markdown files."
        panel.directoryURL =
            (NSDocumentController.shared.currentDocument as? MarkdownDocument)?.model.browsedFolder
            ?? settings.lastBrowsedFolderURL
        if panel.runModal() == .OK, let folder = panel.url { openFolderWindow(folder) }
    }

    @objc func checkForUpdates(_ sender: Any?) { UpdateChecker.checkForUpdates() }

    @objc func setTheme(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String, let theme = Theme.ID(rawValue: id) {
            settings.themeID = theme
        }
    }

    @objc func zoomIn(_ sender: Any?) { changeZoom { $0.zoomIn() } }
    @objc func zoomOut(_ sender: Any?) { changeZoom { $0.zoomOut() } }
    @objc func resetZoom(_ sender: Any?) { changeZoom { $0.resetZoom() } }

    @objc func increaseFontSize(_ sender: Any?) { changeFontSize { $0.increaseFontSize() } }
    @objc func decreaseFontSize(_ sender: Any?) { changeFontSize { $0.decreaseFontSize() } }

    private func changeFontSize(_ change: (AppSettings) -> Void) {
        change(settings)
        HUD.shared.show("Font Size \(FontSize.describe(settings.fontSize))")
    }

    private func changeZoom(_ change: (AppSettings) -> Void) {
        change(settings)
        HUD.shared.show("Zoom \(Zoom.describe(settings.zoom))")
    }

    @objc func openHelp(_ sender: Any?) { NSWorkspace.shared.open(AppInfo.help) }
    @objc func openMarkdownGuide(_ sender: Any?) { NSWorkspace.shared.open(AppInfo.markdownGuide) }
    @objc func reportIssue(_ sender: Any?) { NSWorkspace.shared.open(AppInfo.issues) }
    @objc func openReleaseNotes(_ sender: Any?) { NSWorkspace.shared.open(AppInfo.releases) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(setTheme(_:)) {
            menuItem.state = (menuItem.representedObject as? String) == settings.themeID.rawValue ? .on : .off
        }
        return true
    }
}
