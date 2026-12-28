import AppKit
import MacMDKit
import SwiftUI

/// Floating palette to jump to any Markdown file in the browsed folder or recent documents (⇧⌘O).
struct QuickOpenView: View {
    @Bindable var model: DocumentModel
    @Environment(\.zoom) private var zoom
    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var isFocused: Bool

    private struct Candidate: Identifiable {
        let url: URL
        let name: String
        let subtitle: String
        var id: String { FileNavigation.realPath(url) }
    }

    private var candidates: [Candidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = model.markdownIndex {
            let entries = trimmed.isEmpty ? Array(index.entries.prefix(50)) : index.matches(trimmed, limit: 50)
            return entries.map { entry in
                let folder = (entry.relativePath as NSString).deletingLastPathComponent
                return Candidate(url: entry.url, name: entry.url.lastPathComponent, subtitle: folder)
            }
        }
        // Without a browsed folder, fall back to recent Markdown documents.
        let recent = NSDocumentController.shared.recentDocumentURLs.filter { url in
            MarkdownFile.isMarkdown(url) && FileManager.default.fileExists(atPath: url.path)
        }
        let filtered: [URL]
        if trimmed.isEmpty {
            filtered = recent
        } else {
            let needle = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            filtered = recent.filter {
                $0.path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(needle)
            }
        }
        return filtered.prefix(50).map { url in
            Candidate(
                url: url,
                name: url.lastPathComponent,
                subtitle: url.deletingLastPathComponent().lastPathComponent
            )
        }
    }

    var body: some View {
        let items = candidates
        let currentPath = model.fileURL.map(FileNavigation.realPath)

        ZStack(alignment: .top) {
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture { model.hideQuickOpen() }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(
                        model.browsedFolder != nil ? "Quick Open in Folder…" : "Quick Open Recent Files…",
                        text: $query
                    )
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit { openSelected(from: items) }
                    .accessibilityIdentifier("quickOpenField")
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear")
                    }
                }
                .font(.system(size: 14 * zoom))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider()

                if items.isEmpty {
                    Text(
                        query.isEmpty
                            ? "Open a folder or document to use Quick Open."
                            : "No matching Markdown files."
                    )
                    .font(.system(size: 13 * zoom))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    let isSelected = index == selectedIndex
                                    let isCurrent = item.id == currentPath
                                    Button {
                                        open(item)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "doc.text")
                                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.name)
                                                    .font(
                                                        .system(
                                                            size: 13 * zoom, weight: isCurrent ? .semibold : .regular)
                                                    )
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                if !item.subtitle.isEmpty {
                                                    Text(item.subtitle)
                                                        .font(.system(size: 11 * zoom))
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                        .truncationMode(.head)
                                                }
                                            }
                                            Spacer()
                                            if isCurrent {
                                                Text("Open")
                                                    .font(.system(size: 10 * zoom, weight: .medium))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            RoundedRectangle(cornerRadius: Theme.panelRadius / 2)
                                                .fill(isSelected ? Color.accentColor.opacity(0.18) : .clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(index)
                                }
                            }
                            .padding(6)
                        }
                        .frame(maxHeight: 280)
                        .onChange(of: selectedIndex) { _, idx in
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                }
            }
            .frame(width: min(460 * zoom, 560))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
            .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
            .padding(.top, 48)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("quickOpenPalette")
        }
        .onAppear {
            selectedIndex = 0
            isFocused = true
        }
        .onChange(of: query) { selectedIndex = 0 }
        .onExitCommand { model.hideQuickOpen() }
        .onKeyPress(.upArrow) {
            guard !items.isEmpty else { return .ignored }
            selectedIndex = (selectedIndex - 1 + items.count) % items.count
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !items.isEmpty else { return .ignored }
            selectedIndex = (selectedIndex + 1) % items.count
            return .handled
        }
    }

    private func openSelected(from items: [Candidate]) {
        guard items.indices.contains(selectedIndex) else { return }
        open(items[selectedIndex])
    }

    private func open(_ candidate: Candidate) {
        model.hideQuickOpen()
        LinkRouter.openFile(candidate.url, browsing: model.browsedFolder)
    }
}
