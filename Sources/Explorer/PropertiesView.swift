import ExplorerCore
import SwiftUI

struct PropertiesView: View {
    let urls: [URL]
    @Environment(\.dismiss) private var dismiss
    @State private var info: SizeInfo?

    var body: some View {
        let entries = urls.map { FileOps.entry(for: $0) }
        let single = entries.count == 1 ? entries[0] : nil
        let hasFolders = entries.contains { $0.isFolder || $0.isPackage }

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: IconCache.icon(for: urls[0], size: 48))
                Text(single?.name ?? "\(urls.count) items")
                    .font(.title3)
                    .textSelection(.enabled)
                    .lineLimit(2)
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 7) {
                if let single {
                    row("Type:", single.kind)
                }
                row("Location:", urls[0].deletingLastPathComponent().path)
                row("Size:", sizeText)
                if hasFolders {
                    row("Contains:", info.map { "\($0.files.formatted()) files, \($0.folders.formatted()) folders" } ?? "Calculating…")
                }
                if let single {
                    Divider().gridCellColumns(2)
                    if let created = single.created { row("Created:", created.formatted(date: .long, time: .shortened)) }
                    row("Modified:", single.modified.formatted(date: .long, time: .shortened))
                }
            }
            HStack {
                Spacer()
                Button("OK") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task {
            let targets = urls
            info = await Task.detached(priority: .userInitiated) { FileOps.sizeInfo(of: targets) }.value
        }
    }

    private var sizeText: String {
        guard let info else { return "Calculating…" }
        let pretty = ByteCountFormatter.string(fromByteCount: info.bytes, countStyle: .file)
        return "\(pretty) (\(info.bytes.formatted()) bytes)"
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).lineLimit(3)
        }
    }
}
