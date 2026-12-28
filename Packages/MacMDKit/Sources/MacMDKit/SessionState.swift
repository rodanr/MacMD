import Foundation

/// The documents and folder that were open when the app last closed, so relaunching can pick up
/// where you left off. Paths are stored as strings (real paths where available) so encoding is
/// portable and independent of file-system state.
public struct SessionState: Codable, Equatable, Sendable {
    public struct OpenDocument: Codable, Equatable, Sendable {
        public let filePath: String
        public let browsedFolderPath: String?

        public init(filePath: String, browsedFolderPath: String? = nil) {
            self.filePath = filePath
            self.browsedFolderPath = browsedFolderPath
        }
    }

    public var documents: [OpenDocument]
    public var activeFilePath: String?
    public var lastBrowsedFolderPath: String?

    public init(
        documents: [OpenDocument] = [],
        activeFilePath: String? = nil,
        lastBrowsedFolderPath: String? = nil
    ) {
        self.documents = documents
        self.activeFilePath = activeFilePath
        self.lastBrowsedFolderPath = lastBrowsedFolderPath
    }

    /// Documents that still exist on disk, deduplicated in order, with missing browsed folders cleared.
    public func existingDocuments(
        fileExists: (String) -> Bool,
        directoryExists: (String) -> Bool
    ) -> [OpenDocument] {
        var seen: Set<String> = []
        var result: [OpenDocument] = []
        for doc in documents {
            guard !doc.filePath.isEmpty, seen.insert(doc.filePath).inserted, fileExists(doc.filePath) else {
                continue
            }
            let folder = doc.browsedFolderPath.flatMap { path in
                !path.isEmpty && directoryExists(path) ? path : nil
            }
            result.append(OpenDocument(filePath: doc.filePath, browsedFolderPath: folder))
        }
        return result
    }

    /// The last browsed folder if it still exists on disk.
    public func existingLastBrowsedFolder(directoryExists: (String) -> Bool) -> String? {
        guard let path = lastBrowsedFolderPath, !path.isEmpty, directoryExists(path) else { return nil }
        return path
    }
}
