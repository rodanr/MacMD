import AppKit
import MacMDKit
import Observation

/// User preferences, persisted in `UserDefaults` and observable from SwiftUI and AppKit.
@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum LineWidth: String, CaseIterable, Identifiable {
        case narrow, medium, wide, full
        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        /// Characters per line (`nil` = fill the window). Measured in characters, like CSS `ch`, so the
        /// editor and Read mode agree and the column grows with zoom.
        var characters: Int? {
            switch self {
            case .narrow: 56
            case .medium: 68
            case .wide: 84
            case .full: nil
            }
        }

        /// The reader's `--measure`.
        var cssMeasure: String { characters.map { "\($0)ch" } ?? "none" }
    }

    var themeID: Theme.ID { didSet { store(themeID.rawValue, for: .theme) } }
    var appearance: Appearance { didSet { store(appearance.rawValue, for: .appearance); applyAppearance() } }
    /// Scales everything in the window: editor, Read mode, sidebar and status bar (see `Zoom`).
    var zoom: Double { didSet { store(zoom, for: .zoom) } }
    /// The editor and Read mode text size in points, before zoom (see `FontSize`).
    var fontSize: Double { didSet { store(fontSize, for: .fontSize) } }
    var lineWidth: LineWidth { didSet { store(lineWidth.rawValue, for: .lineWidth) } }
    var focusModeByDefault: Bool { didSet { store(focusModeByDefault, for: .focusMode) } }
    var typewriterModeByDefault: Bool { didSet { store(typewriterModeByDefault, for: .typewriterMode) } }
    var spellChecking: Bool { didSet { store(spellChecking, for: .spellChecking) } }
    var openInReadMode: Bool { didSet { store(openInReadMode, for: .openInReadMode) } }
    var vimMode: Bool { didSet { store(vimMode, for: .vimMode) } }
    /// The sidebar as last left, so new windows and tabs open the same way.
    var sidebarVisible: Bool { didSet { store(sidebarVisible, for: .sidebarVisible) } }
    var sidebarTab: String { didSet { store(sidebarTab, for: .sidebarTab) } }
    /// Offer to continue from where a file was last read when it is reopened.
    var offerResume: Bool { didSet { store(offerResume, for: .offerResume) } }
    /// Reopen the documents that were open when the app last closed.
    var reopenLastSession: Bool { didSet { store(reopenLastSession, for: .reopenLastSession) } }
    /// The folder last browsed in the Files sidebar, remembered across launches.
    var lastBrowsedFolderPath: String { didSet { store(lastBrowsedFolderPath, for: .lastBrowsedFolder) } }

    /// Where each file was last read. Updated in memory as you read, written out by `saveReadingPositions()`.
    @ObservationIgnored private var readingPositions: ReadingPositionStore
    /// Documents that were open when the app last resigned or quit.
    @ObservationIgnored private(set) var sessionState: SessionState

    var lastBrowsedFolderURL: URL? {
        guard !lastBrowsedFolderPath.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: lastBrowsedFolderPath, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return nil }
        return URL(filePath: lastBrowsedFolderPath, directoryHint: .isDirectory)
    }

    func recordBrowsedFolder(_ url: URL) {
        let path = FileNavigation.realPath(url)
        if lastBrowsedFolderPath != path { lastBrowsedFolderPath = path }
    }

    func saveSession(_ session: SessionState) {
        sessionState = session
        // Never overwrite the user's saved session during a test run that pinned `-reopenLastSession`.
        if defaults.volatileDomain(forName: UserDefaults.argumentDomain)[Key.reopenLastSession.rawValue] != nil {
            return
        }
        guard let data = try? JSONEncoder().encode(session) else { return }
        store(data, for: .sessionState)
    }

    func readingPosition(for url: URL) -> ReadingPosition? {
        readingPositions.position(for: FileNavigation.realPath(url))
    }

    func recordReadingPosition(_ position: ReadingPosition, for url: URL) {
        readingPositions.record(position, for: FileNavigation.realPath(url))
    }

    func saveReadingPositions() {
        guard let data = try? JSONEncoder().encode(readingPositions) else { return }
        store(data, for: .readingPositions)
    }

    var theme: Theme { Theme(id: themeID, fontSize: fontSize * zoom) }

    /// How much Read mode scales: zoom times the font size relative to the default.
    var readerScale: Double { zoom * fontSize / FontSize.standard }

    private let defaults: UserDefaults

    private enum Key: String {
        case theme, appearance, zoom, lineWidth, focusMode, typewriterMode, spellChecking, openInReadMode
        case vimMode, sidebarVisible, sidebarTab, fontSize, offerResume, readingPositions
        case reopenLastSession, lastBrowsedFolder, sessionState
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        themeID = defaults.string(forKey: Key.theme.rawValue).flatMap(Theme.ID.init) ?? .paper
        appearance = defaults.string(forKey: Key.appearance.rawValue).flatMap(Appearance.init) ?? .system
        zoom = Zoom.sanitized(defaults.object(forKey: Key.zoom.rawValue) as? Double ?? Zoom.actualSize)
        fontSize = FontSize.sanitized(defaults.object(forKey: Key.fontSize.rawValue) as? Double ?? FontSize.standard)
        lineWidth = defaults.string(forKey: Key.lineWidth.rawValue).flatMap(LineWidth.init) ?? .medium
        focusModeByDefault = defaults.bool(forKey: Key.focusMode.rawValue)
        typewriterModeByDefault = defaults.bool(forKey: Key.typewriterMode.rawValue)
        spellChecking = defaults.object(forKey: Key.spellChecking.rawValue) as? Bool ?? true
        openInReadMode = defaults.bool(forKey: Key.openInReadMode.rawValue)
        vimMode = defaults.bool(forKey: Key.vimMode.rawValue)
        sidebarVisible = defaults.bool(forKey: Key.sidebarVisible.rawValue)
        sidebarTab = defaults.string(forKey: Key.sidebarTab.rawValue) ?? "outline"
        offerResume = defaults.object(forKey: Key.offerResume.rawValue) as? Bool ?? true
        reopenLastSession = defaults.object(forKey: Key.reopenLastSession.rawValue) as? Bool ?? true
        lastBrowsedFolderPath = defaults.string(forKey: Key.lastBrowsedFolder.rawValue) ?? ""
        readingPositions =
            defaults.data(forKey: Key.readingPositions.rawValue)
            .flatMap { try? JSONDecoder().decode(ReadingPositionStore.self, from: $0) } ?? ReadingPositionStore()
        sessionState =
            defaults.data(forKey: Key.sessionState.rawValue)
            .flatMap { try? JSONDecoder().decode(SessionState.self, from: $0) } ?? SessionState()
    }

    func applyAppearance() {
        NSApp?.appearance =
            switch appearance {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
    }

    func zoomIn() { zoom = Zoom.zoomedIn(from: zoom) }
    func zoomOut() { zoom = Zoom.zoomedOut(from: zoom) }
    func resetZoom() { zoom = Zoom.actualSize }
    func increaseFontSize() { fontSize = FontSize.bigger(than: fontSize) }
    func decreaseFontSize() { fontSize = FontSize.smaller(than: fontSize) }
    func resetFontSize() { fontSize = FontSize.standard }

    private func store(_ value: Any, for key: Key) {
        // A setting given on the command line (`-theme mono`, as the UI tests pin every setting) applies to this
        // run only: changing it must not overwrite the preference saved for normal launches.
        if defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key.rawValue] != nil { return }
        defaults.set(value, forKey: key.rawValue)
    }
}
