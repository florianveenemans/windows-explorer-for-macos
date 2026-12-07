import AppKit
import ExplorerCore
import SwiftUI

/// One running copy / move / compress / extract, as shown in the progress window.
@Observable
final class FileOperation: Identifiable {
    enum Kind { case copy, move, compress, extract }

    let id = UUID()
    let kind: Kind
    let title: String
    let totalItems: Int
    @ObservationIgnored let box = TransferProgress()

    private(set) var snapshot = TransferProgress().snapshot
    private(set) var bytesPerSecond: Double = 0
    @ObservationIgnored private var samples: [(time: Date, bytes: Int64)] = []

    init(kind: Kind, title: String, totalItems: Int) {
        self.kind = kind
        self.title = title
        self.totalItems = totalItems
    }

    var verb: String {
        switch kind {
        case .copy: return "Copying"
        case .move: return "Moving"
        case .compress: return "Compressing"
        case .extract: return "Extracting"
        }
    }

    /// nil while the total isn't known (archives, or still calculating).
    var fraction: Double? {
        guard let total = snapshot.totalBytes, total > 0 else { return nil }
        return min(Double(snapshot.doneBytes) / Double(total), 1)
    }

    var secondsLeft: Double? {
        guard let total = snapshot.totalBytes, bytesPerSecond > 0, !snapshot.isPaused else { return nil }
        return Double(max(total - snapshot.doneBytes, 0)) / bytesPerSecond
    }

    func refresh() {
        snapshot = box.snapshot
        let now = Date()
        if snapshot.isPaused {
            samples.removeAll()
            bytesPerSecond = 0
            return
        }
        samples.append((now, snapshot.doneBytes))
        samples.removeAll { now.timeIntervalSince($0.time) > 3 } // speed over the last 3 seconds
        if let first = samples.first, let last = samples.last, last.time.timeIntervalSince(first.time) > 0.5 {
            bytesPerSecond = Double(last.bytes - first.bytes) / last.time.timeIntervalSince(first.time)
        }
    }

    func togglePause() {
        box.setPaused(!box.isPaused)
        refresh()
    }

    func cancel() {
        box.cancel()
        refresh()
    }
}

/// Runs file operations in the background and keeps the progress window up to date.
@Observable
final class OperationCenter {
    static let shared = OperationCenter()
    static let windowID = "operations"

    private(set) var operations: [FileOperation] = []
    @ObservationIgnored var openWindow: OpenWindowAction?
    @ObservationIgnored private var timer: Timer?

    /// `work` runs on a background thread; `done` runs on the main thread afterwards.
    func start<Result>(_ operation: FileOperation, work: @escaping (TransferProgress) -> Result,
                       done: @escaping (Result) -> Void) {
        operations.append(operation)
        startTimer()
        // Like Explorer, only show the window when something takes more than a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.operations.contains(where: { $0 === operation }) else { return }
            self.showWindow()
        }
        let box = operation.box
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { work(box) }.value
            self?.operations.removeAll { $0 === operation }
            done(result)
        }
    }

    func showWindow() {
        openWindow?(id: Self.windowID)
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.operations.forEach { $0.refresh() }
            if self.operations.isEmpty {
                self.timer?.invalidate()
                self.timer = nil
            }
        }
    }
}

/// Explorer's progress dialog: one block per running operation.
struct OperationsView: View {
    private var center = OperationCenter.shared
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if center.operations.isEmpty {
                Text("No file operations running.")
                    .foregroundStyle(.secondary)
                    .padding(20)
            }
            ForEach(Array(center.operations.enumerated()), id: \.element.id) { index, operation in
                if index > 0 { Divider() }
                OperationRow(operation: operation)
            }
        }
        .frame(width: 460, alignment: .leading)
        .onChange(of: center.operations.isEmpty) { _, empty in
            if empty { dismissWindow(id: OperationCenter.windowID) }
        }
    }
}

private struct OperationRow: View {
    let operation: FileOperation

    var body: some View {
        let snap = operation.snapshot
        VStack(alignment: .leading, spacing: 8) {
            Text(operation.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
            HStack(spacing: 10) {
                Group {
                    if let fraction = operation.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                .tint(snap.isPaused ? .orange : .accentColor)
                Button { operation.togglePause() } label: {
                    Image(systemName: snap.isPaused ? "play.fill" : "pause.fill").frame(width: 22, height: 22)
                }
                .buttonStyle(HoverButtonStyle())
                .help(snap.isPaused ? "Resume" : "Pause")
                .disabled(snap.isCancelled)
                Button { operation.cancel() } label: {
                    Image(systemName: "xmark").frame(width: 22, height: 22)
                }
                .buttonStyle(HoverButtonStyle())
                .help("Cancel")
                .disabled(snap.isCancelled)
            }
            Text(statusLabel(snap))
                .font(.system(size: 12))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
                if !snap.currentName.isEmpty && !snap.isCancelled {
                    GridRow {
                        Text("Name:").foregroundStyle(.secondary)
                        Text(snap.currentName).lineLimit(1).truncationMode(.middle)
                    }
                }
                if let detail = detailLabel(snap) {
                    GridRow {
                        Text("Speed:").foregroundStyle(.secondary)
                        Text(detail)
                    }
                }
            }
            .font(.system(size: 12))
        }
        .padding(16)
    }

    private func statusLabel(_ snap: TransferProgress.Snapshot) -> String {
        if snap.isCancelled { return "Cancelling…" }
        let done = ByteCountFormatter.string(fromByteCount: snap.doneBytes, countStyle: .file)
        var text: String
        if let fraction = operation.fraction, let total = snap.totalBytes {
            text = "\(Int(fraction * 100))% complete — \(done) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        } else {
            text = snap.doneBytes > 0 ? "\(done) written" : "Working…"
        }
        if operation.totalItems > 1 { text += " · item \(min(snap.itemsDone + 1, operation.totalItems)) of \(operation.totalItems)" }
        if snap.isPaused { text = "Paused — " + text }
        return text
    }

    private func detailLabel(_ snap: TransferProgress.Snapshot) -> String? {
        guard operation.bytesPerSecond > 0, !snap.isPaused else { return nil }
        var text = ByteCountFormatter.string(fromByteCount: Int64(operation.bytesPerSecond), countStyle: .file) + "/s"
        if let left = operation.secondsLeft { text += " · " + Self.remaining(left) }
        return text
    }

    static func remaining(_ seconds: Double) -> String {
        switch seconds {
        case ..<5: return "a few seconds left"
        case ..<60: return "about \(Int(seconds.rounded())) seconds left"
        case ..<3600: return "about \(Int((seconds / 60).rounded())) minutes left"
        default: return "about \(Int((seconds / 3600).rounded())) hours left"
        }
    }
}
