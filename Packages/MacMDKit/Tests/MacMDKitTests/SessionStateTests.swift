import Foundation
import Testing

@testable import MacMDKit

@Suite struct SessionStateTests {
    @Test func roundTripsThroughJSON() throws {
        let state = SessionState(
            documents: [
                .init(filePath: "/docs/a.md", browsedFolderPath: "/docs"),
                .init(filePath: "/notes/b.md", browsedFolderPath: nil),
            ],
            activeFilePath: "/notes/b.md",
            lastBrowsedFolderPath: "/docs"
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SessionState.self, from: data)
        #expect(decoded == state)
    }

    @Test func filtersMissingFilesDeduplicatesAndClearsMissingFolders() {
        let state = SessionState(
            documents: [
                .init(filePath: "/docs/a.md", browsedFolderPath: "/docs"),
                .init(filePath: "/docs/missing.md", browsedFolderPath: "/docs"),
                .init(filePath: "/docs/a.md", browsedFolderPath: "/other"),
                .init(filePath: "/notes/b.md", browsedFolderPath: "/deleted-folder"),
                .init(filePath: "", browsedFolderPath: "/docs"),
            ],
            activeFilePath: "/docs/a.md",
            lastBrowsedFolderPath: "/deleted-folder"
        )

        let existingFiles: Set<String> = ["/docs/a.md", "/notes/b.md"]
        let existingDirs: Set<String> = ["/docs"]

        let docs = state.existingDocuments(
            fileExists: { existingFiles.contains($0) },
            directoryExists: { existingDirs.contains($0) }
        )
        #expect(
            docs == [
                .init(filePath: "/docs/a.md", browsedFolderPath: "/docs"),
                .init(filePath: "/notes/b.md", browsedFolderPath: nil),
            ]
        )
        #expect(state.existingLastBrowsedFolder(directoryExists: { existingDirs.contains($0) }) == nil)
    }

    @Test func returnsExistingLastBrowsedFolder() {
        let state = SessionState(lastBrowsedFolderPath: "/docs")
        #expect(state.existingLastBrowsedFolder(directoryExists: { $0 == "/docs" }) == "/docs")
    }
}
