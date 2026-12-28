import AppKit
import MacMDKit
import Observation
import SwiftUI

/// Per-document UI state shared by the editor, the reader, the sidebar and the status bar.
///
/// The `NSTextStorage` is the single source of truth for the text; everything else
/// (outline, statistics) is derived from it with a short debounce.
@MainActor @Observable
final class DocumentModel {
    enum Mode: String { case edit, read }

    enum SidebarTab: String, CaseIterable, Identifiable {
        case outline, files
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    /// Above this size live styling is turned off to keep typing instant.
    static let largeDocumentThreshold = 2_000_000

    @ObservationIgnored let textStorage = NSTextStorage()
    @ObservationIgnored private var storageObserver: StorageObserver?
    @ObservationIgnored private var derivedUpdate: Task<Void, Never>?

    var mode: Mode
    // Remembered for new windows. Settings are written only on a real change: SwiftUI re-sets these
    // bindings on every update, and an unconditional write would redraw every window in a loop.
    var sidebarTab: SidebarTab {
        didSet {
            if settings.sidebarTab != sidebarTab.rawValue { settings.sidebarTab = sidebarTab.rawValue }
        }
    }
    var sidebarVisibility: NavigationSplitViewVisibility {
        didSet {
            let visible = sidebarVisibility != .detailOnly
            if settings.sidebarVisible != visible { settings.sidebarVisible = visible }
        }
    }
    /// The folder shown in the Files sidebar. Kept here, not in the view, so it survives hiding the sidebar
    /// and can be handed to files opened from it.
    var browsedFolder: URL? {
        didSet {
            guard browsedFolder?.standardizedFileURL != oldValue?.standardizedFileURL else { return }
            // A folder already browsed in another document comes with its tree and index, so a new tab shows the
            // same list at once (brought up to date here, and by the watcher below).
            let remembered = browsedFolder.flatMap { FolderMemory.shared.snapshot(for: FileNavigation.realPath($0)) }
            remembered?.tree.refreshLoaded()
            fileTree = remembered?.tree ?? browsedFolder.map { FileNode(url: $0, isDirectory: true) }
            // The root stays open too, so it shows open if a later root is its parent.
            if let browsedFolder {
                expandedFolders.insert(FileNavigation.realPath(browsedFolder))
                settings.recordBrowsedFolder(browsedFolder)
            }
            selectedFolder = nil
            markdownIndex = remembered?.index
            rescanMarkdown()
            revealInFiles()
            // Files created, renamed or deleted anywhere (here, Finder, git) show up in the list.
            folderWatcher = browsedFolder.map { folder in
                FolderWatcher(folder: folder) { [weak self] changed in
                    self?.fileTree?.refreshLoaded(changed)
                    if self?.mayChangeMarkdown(changed) == true { self?.rescanMarkdown(after: .milliseconds(500)) }
                }
            }
        }
    }
    private(set) var fileTree: FileNode?
    @ObservationIgnored private var folderWatcher: FolderWatcher?
    /// The Markdown below the browsed folder: quiets folders without any, and feeds the Files filter. Nil
    /// until the first scan finishes.
    private(set) var markdownIndex: MarkdownIndex?
    @ObservationIgnored private var indexScan: Task<Void, Never>?
    /// Folders open in the Files sidebar, as `FileNavigation.realPath`s; shared by every document.
    var expandedFolders: Set<String> {
        get { FolderMemory.shared.expanded }
        set { FolderMemory.shared.expanded = newValue }
    }
    /// The folder last clicked in the Files sidebar: New File creates there.
    var selectedFolder: URL?
    /// The file the Files sidebar scrolls to (the current one, once revealed).
    private(set) var filesScrollTarget: URL?
    /// A section to show once the document can show it (a link to `file.md#section` opened the file). Only for
    /// the text as loaded: the first edit drops it, so the caret never jumps while you type.
    @ObservationIgnored var pendingAnchor: String?
    /// The outline matches the loaded text (it is computed shortly after loading).
    @ObservationIgnored private var hasOutline = false
    @ObservationIgnored private let settings: AppSettings
    var isFocusMode: Bool
    var isTypewriterMode: Bool
    var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            revealInFiles()
            evaluateResumeOffer()
        }
    }
    private(set) var outline: [OutlineItem] = []
    private(set) var stats = DocumentStats(text: "")
    /// 1-based caret position.
    /// The Vim mode line ("NORMAL", "INSERT", …), or nil when Vim mode is off.
    var vimStatus: String?
    var caretLine = 1 {
        didSet { if caretLine != oldValue { scheduleReadingPositionSave() } }
    }
    /// The first source line visible in Read mode, as last reported by the reader.
    var readerTopLine: Int? {
        didSet {
            guard readerTopLine != oldValue else { return }
            // The first report (nil -> line) is the page loading, not the reader scrolling away.
            if oldValue != nil { resumeOffer = nil }
            scheduleReadingPositionSave()
        }
    }
    var caretColumn = 1
    /// Read-mode search: the bar's visibility, its query, and whether the last search found nothing.
    var isFindBarVisible = false
    var findQuery = ""
    private(set) var findHasNoMatch = false
    private(set) var findFocusRequest = 0
    /// Incrementing this asks the Files sidebar filter to take keyboard focus.
    private(set) var filesFilterFocusRequest = 0
    /// Quick Open palette visibility.
    var isQuickOpenVisible = false
    /// The first source line visible in Edit mode; the outline follows it as the view scrolls.
    var editorTopLine = 1
    /// Where this file was last read, offered once after it loads. Nil when there is nothing to offer or it
    /// was taken, dismissed, or overtaken by editing or scrolling.
    private(set) var resumeOffer: ReadingPosition.Target?
    @ObservationIgnored private var didEvaluateResume = false
    @ObservationIgnored private var positionSave: Task<Void, Never>?
    /// Incremented on every character edit; lets views know their snapshot is stale.
    private(set) var revision = 0
    private(set) var isLargeDocument = false

    /// Set by the editor and reader so commands can be routed to whichever is visible.
    @ObservationIgnored weak var editor: MarkdownTextView? {
        didSet { revealPendingAnchorInEditor() }
    }
    /// Created the first time Read mode is shown, then kept for instant switching.
    @ObservationIgnored private(set) var reader: ReaderController?

    func makeReaderIfNeeded() -> ReaderController {
        if let reader { return reader }
        let controller = ReaderController(model: self)
        reader = controller
        return controller
    }

    init(settings: AppSettings = .shared) {
        self.settings = settings
        mode = settings.openInReadMode ? .read : .edit
        sidebarTab = SidebarTab(rawValue: settings.sidebarTab) ?? .outline
        sidebarVisibility = settings.sidebarVisible ? .all : .detailOnly
        isFocusMode = settings.focusModeByDefault
        isTypewriterMode = settings.typewriterModeByDefault
        storageObserver = StorageObserver { [weak self] in self?.textDidChange() }
        textStorage.delegate = storageObserver
    }

    var text: String { textStorage.string }

    /// Replaces the whole text (used when loading or reverting), keeping the caret if possible.
    func replaceText(_ newText: String) {
        let selection = editor?.selectedRange()
        textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length), with: newText)
        if let selection, let editor {
            let location = min(selection.location, textStorage.length)
            editor.setSelectedRange(NSRange(location: location, length: 0))
        }
        editor?.undoManager?.removeAllActions()
    }

    // MARK: Resume reading

    /// Decides once, after the text and outline are ready and the file's location is known, whether to offer
    /// to continue where the file was last read. Only for the text as loaded: never after an edit or reload,
    /// and never when a link already asked for a section.
    private func evaluateResumeOffer() {
        guard !didEvaluateResume, hasOutline, let url = fileURL else { return }
        didEvaluateResume = true
        guard revision == 1, pendingAnchor == nil, settings.offerResume,
            let saved = settings.readingPosition(for: url)
        else { return }
        resumeOffer = saved.resolve(in: text)
    }

    func dismissResumeOffer() { resumeOffer = nil }

    // MARK: Read-mode search

    func showFindBar() {
        isFindBarVisible = true
        findFocusRequest += 1
    }

    func hideFindBar() {
        isFindBarVisible = false
        findHasNoMatch = false
        reader?.endFind()
    }

    func showQuickOpen() { isQuickOpenVisible = true }
    func hideQuickOpen() { isQuickOpenVisible = false }

    func focusFilesFilter() {
        sidebarTab = .files
        sidebarVisibility = .all
        filesFilterFocusRequest += 1
    }

    func collapseAllFolders() {
        guard let root = fileTree else { return }
        expandedFolders = expandedFolders.filter { !$0.hasPrefix(root.path + "/") }
    }

    /// Selects the next or previous match of `findQuery` in the reader.
    func findInReader(backwards: Bool = false) {
        guard let reader, !findQuery.isEmpty else {
            findHasNoMatch = false
            return
        }
        let query = findQuery
        Task {
            let found = await reader.find(query, backwards: backwards)
            if query == findQuery { findHasNoMatch = !found }
        }
    }

    /// Jumps to the offered position, in the mode it was left in.
    func continueReading() {
        guard let offer = resumeOffer else { return }
        resumeOffer = nil
        if (offer.readMode ? Mode.read : .edit) != mode { toggleMode() }
        switch mode {
        case .read:
            let reader = makeReaderIfNeeded()
            reader.pendingLine = offer.line
            if reader.isLoaded { reader.scroll(toLine: offer.line) }
        case .edit:
            editor?.scroll(toLine: offer.line, select: false)
        }
    }

    private func currentReadingPosition() -> ReadingPosition? {
        let line: Int
        switch mode {
        case .edit: line = editor?.topVisibleLine() ?? caretLine
        case .read:
            guard let reading = readerTopLine ?? reader?.lastTopLine else { return nil }
            line = reading
        }
        return .make(line: line, outline: outline, readMode: mode == .read)
    }

    /// Remembers the current position. Held back while an offer is pending so merely opening the file
    /// (which sits at the top) cannot overwrite the position the offer points to.
    func saveReadingPosition(flush: Bool = false) {
        positionSave?.cancel()
        guard didEvaluateResume, resumeOffer == nil, let url = fileURL, let position = currentReadingPosition()
        else { return }
        settings.recordReadingPosition(position, for: url)
        if flush { settings.saveReadingPositions() }
    }

    private func scheduleReadingPositionSave() {
        positionSave?.cancel()
        positionSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveReadingPosition()
        }
    }

    func toggleFocusMode() {
        isFocusMode.toggle()
        HUD.shared.show(isFocusMode ? "Focus Mode On: other paragraphs are dimmed" : "Focus Mode Off")
    }

    func toggleTypewriterMode() {
        isTypewriterMode.toggle()
        HUD.shared.show(
            isTypewriterMode ? "Typewriter Mode On: the line you type stays centered" : "Typewriter Mode Off")
    }

    func toggleMode() {
        let line = mode == .edit ? editor?.topVisibleLine() : nil
        mode = mode == .edit ? .read : .edit
        switch mode {
        case .read:
            let reader = makeReaderIfNeeded()
            if let line { reader.pendingLine = line }
            // The hidden editor must never receive keystrokes (they would silently edit the file).
            editor?.window?.makeFirstResponder(reader.webView)
        case .edit:
            if isFindBarVisible { hideFindBar() }
            if let line = reader?.lastTopLine { editor?.scroll(toLine: line, select: false) }
            if let editor { editor.window?.makeFirstResponder(editor) }
        }
    }

    /// Jumps to an outline item in whichever mode is active.
    func reveal(_ item: OutlineItem) {
        switch mode {
        case .edit: editor?.scroll(toLine: item.line, select: true)
        case .read: reader?.scroll(toAnchor: item.slug)
        }
    }

    /// Scans the browsed folder off the main thread; a newer scan replaces one still running.
    private func rescanMarkdown(after delay: Duration = .zero) {
        indexScan?.cancel()
        guard let root = browsedFolder else { return }
        indexScan = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let index = await Task.detached(priority: .utility) { MarkdownIndex.scan(root: root) }.value
            guard !Task.isCancelled, let self, self.browsedFolder == root else { return }
            if self.markdownIndex != index { self.markdownIndex = index }
            if let tree = self.fileTree { FolderMemory.shared.store(index: index, tree: tree) }
        }
    }

    /// Changes only inside hidden or skipped folders (`.git`, `node_modules`, build output) never change
    /// the index, so builds and git don't trigger rescans. Only the part below the browsed folder counts: the
    /// folder itself may well live in a hidden one.
    private func mayChangeMarkdown(_ changed: Set<String>?) -> Bool {
        guard let changed, let root = browsedFolder else { return true }
        let rootPath = FileNavigation.realPath(root)
        return changed.contains { path in
            guard path.hasPrefix(rootPath + "/") else { return true }
            return !path.dropFirst(rootPath.count + 1).split(separator: "/").contains { component in
                component.hasPrefix(".") || MarkdownIndex.skippedFolders.contains(String(component))
            }
        }
    }

    /// Opens the Files sidebar's folders down to the current file and scrolls to it, so a file opened from a
    /// link or another folder is always in view.
    func revealInFiles() {
        guard let root = browsedFolder, let file = fileURL else { return }
        expandedFolders.formUnion(FileNavigation.folderPaths(from: root, to: file))
        filesScrollTarget = file
    }

    /// Where New File creates: the folder clicked in the Files sidebar, otherwise the current file's folder,
    /// otherwise the browsed folder.
    var currentFolder: URL? {
        if let selectedFolder { return selectedFolder }
        if let file = fileURL, browsedFolder.map({ FileNavigation.isInside(file, folder: $0) }) ?? true {
            return file.deletingLastPathComponent()
        }
        return browsedFolder
    }

    /// Keeps the sidebar's open and selected folders after a folder moved. `oldPath` is its `realPath` from
    /// before the move (a path that no longer exists can't be resolved).
    func folderDidMove(from oldPath: String, to new: URL) {
        let newPath = FileNavigation.realPath(new)
        expandedFolders = Set(
            expandedFolders.map { path in
                path == oldPath || path.hasPrefix(oldPath + "/") ? newPath + path.dropFirst(oldPath.count) : path
            })
        // The selected folder may be the one that moved: resolve its parent, which still exists.
        if let selected = selectedFolder,
            FileNavigation.realPath(selected.deletingLastPathComponent()) + "/" + selected.lastPathComponent == oldPath
        {
            selectedFolder = new
        }
    }

    /// Shows the section with this anchor (a heading's slug), now or once the document has been laid out.
    func reveal(anchor: String) {
        resumeOffer = nil
        switch mode {
        case .edit:
            pendingAnchor = anchor
            revealPendingAnchorInEditor()
        case .read:
            if let reader, reader.isLoaded { reader.scroll(toAnchor: anchor) } else { pendingAnchor = anchor }
        }
    }

    /// Edit mode needs both the outline (to find the heading's line) and the editor; whichever comes last
    /// shows the section, after the editor's first layout.
    private func revealPendingAnchorInEditor() {
        guard mode == .edit, hasOutline, editor != nil, let anchor = pendingAnchor else { return }
        pendingAnchor = nil
        guard let item = outline.first(where: { $0.slug == anchor }) else { return }
        Task { @MainActor [weak self] in self?.editor?.scroll(toLine: item.line, select: true) }
    }

    var isSidebarVisible: Bool { sidebarVisibility != .detailOnly }

    func toggleSidebar() {
        sidebarVisibility = isSidebarVisible ? .detailOnly : .all
    }

    func showSidebar(_ tab: SidebarTab) {
        if sidebarTab == tab, sidebarVisibility != .detailOnly {
            sidebarVisibility = .detailOnly
        } else {
            sidebarTab = tab
            sidebarVisibility = .all
        }
    }

    private func textDidChange() {
        revision += 1
        // Loading the text is the first change; any later one is an edit.
        if revision > 1 {
            pendingAnchor = nil
            resumeOffer = nil
        }
        editor?.textStorageDidChangeCharacters()
        isLargeDocument = textStorage.length > Self.largeDocumentThreshold
        derivedUpdate?.cancel()
        let text = textStorage.string
        let delay: Duration = revision == 1 ? .zero : .milliseconds(250)
        derivedUpdate = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let (outline, stats) = await Task.detached(priority: .utility) {
                (Outline.items(for: text), DocumentStats(text: text))
            }.value
            guard !Task.isCancelled, let self else { return }
            self.outline = outline
            self.stats = stats
            self.hasOutline = true
            // Before the anchor is consumed: a link to a section wins over resuming.
            self.evaluateResumeOffer()
            self.revealPendingAnchorInEditor()
        }
    }
}

/// Forwards character edits (not attribute-only styling passes) from the text storage.
@MainActor
private final class StorageObserver: NSObject, @preconcurrency NSTextStorageDelegate {
    let onCharactersEdited: @MainActor () -> Void

    init(onCharactersEdited: @escaping @MainActor () -> Void) {
        self.onCharactersEdited = onCharactersEdited
    }

    func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange, changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        onCharactersEdited()
    }
}
