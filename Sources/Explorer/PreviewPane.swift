import AppKit
import ExplorerCore
import Quartz
import SwiftUI

/// Explorer's preview pane (Alt+P): a Quick Look preview of the selected file plus its details.
struct PreviewPane: View {
    let state: BrowserState

    var body: some View {
        let selected = state.selectedURLs
        VStack(spacing: 0) {
            if selected.count == 1, let url = selected.first {
                let entry = FileOps.entry(for: url)
                if entry.isFolder {
                    placeholder {
                        Image(nsImage: IconCache.icon(for: url, size: 96))
                        Text(entry.name).font(.headline).multilineTextAlignment(.center)
                        Text(folderSummary(url)).foregroundStyle(.secondary)
                    }
                } else {
                    QuickLookPreview(url: url)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                details(entry)
            } else if selected.count > 1 {
                let bytes = state.visibleEntries.filter { state.selection.contains($0.url) }.compactMap(\.size).reduce(0, +)
                placeholder {
                    Image(systemName: "doc.on.doc").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("\(Plural.items(selected.count)) selected").font(.headline)
                    if bytes > 0 { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).foregroundStyle(.secondary) }
                }
            } else {
                placeholder {
                    Image(systemName: "eye").font(.system(size: 34)).foregroundStyle(.tertiary)
                    Text("Select a file to preview.").foregroundStyle(.secondary)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 8) { content() }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func folderSummary(_ url: URL) -> String {
        let count = (try? FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }.count) ?? 0
        return Plural.items(count)
    }

    private func details(_ entry: FileEntry) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text(entry.name).font(.system(size: 12, weight: .semibold)).gridCellColumns(2).lineLimit(2)
            }
            row("Type", entry.kind)
            if let size = entry.size { row("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
            row("Modified", entry.modified.formatted(date: .abbreviated, time: .shortened))
            if let created = entry.created { row("Created", created.formatted(date: .abbreviated, time: .shortened)) }
        }
        .font(.system(size: 11))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(1)
        }
    }
}

struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = false
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
