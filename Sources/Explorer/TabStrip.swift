import ExplorerCore
import SwiftUI

/// Explorer-style tabs in the title bar. Drag empty space to move the window.
struct TabStrip: View {
    let model: WindowModel
    var leadingInset: CGFloat

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(model.tabs.enumerated()), id: \.element.id) { index, tab in
                TabButton(tab: tab, isActive: index == model.activeIndex,
                          onSelect: { model.select(index) },
                          onClose: { if model.close(index) { NSApp.keyWindow?.performClose(nil) } })
                    .draggable(tab.id.uuidString)
            }
            Button { model.newTab() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle())
            .help("New tab (⌘T)")
            .padding(.leading, 2)

            // Empty title bar: drag to move the window, double-click to zoom.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.zoom(nil) })
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, 8)
        .padding(.top, 6)
        .frame(height: 40, alignment: .bottom)
    }
}

private struct TabButton: View {
    let tab: BrowserState
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @Environment(WindowModel.self) private var model
    @State private var hovering = false
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 6) {
            if tab.isHomePage {
                Image(systemName: "house").frame(width: 16, height: 16)
            } else {
                Image(nsImage: IconCache.icon(for: tab.current))
            }
            Text(tab.isHomePage ? "Home" : FileManager.default.displayName(atPath: tab.current.path))
                .lineLimit(1)
                .truncationMode(.tail)
                .font(.system(size: 12))
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle())
            .opacity(isActive || hovering ? 1 : 0)
            .help("Close tab (⌘W)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(minWidth: 90, idealWidth: 210, maxWidth: 230)
        .frame(height: 34)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                .fill(isActive ? Color(nsColor: .controlBackgroundColor)
                               : Color.primary.opacity(hovering ? 0.06 : 0))
        )
        .overlay(
            UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: dropTargeted ? 2 : 0)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .onDrop(of: [.fileURL, .plainText], delegate: TabDropDelegate(model: model, tab: tab, targeted: $dropTargeted))
        .help(tab.isHomePage ? "Home" : tab.current.path)
    }
}

/// Drop files on a tab to put them in that tab's folder; hold them there to switch to the tab.
/// Also handles dragging tabs to reorder them.
private struct TabDropDelegate: DropDelegate {
    let model: WindowModel
    let tab: BrowserState
    @Binding var targeted: Bool

    private func isFiles(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func validateDrop(info: DropInfo) -> Bool {
        isFiles(info) || info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        targeted = isFiles(info) && !tab.isHomePage
        guard isFiles(info) else { return }
        let binding = _targeted
        let model = model
        let tab = tab
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            if binding.wrappedValue, let index = model.tabs.firstIndex(where: { $0 === tab }) { model.select(index) }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if isFiles(info) {
            if tab.isHomePage { return DropProposal(operation: .forbidden) }
            return DropProposal(operation: NSEvent.modifierFlags.contains(.option) ? .copy : .move)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        let files = info.itemProviders(for: [.fileURL])
        if !files.isEmpty {
            guard !tab.isHomePage else { return false }
            DropLoader.fileURLs(from: files) { urls in _ = tab.drop(urls, into: tab.current) }
            return true
        }
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let model = model
        let tab = tab
        _ = provider.loadObject(ofClass: NSString.self) { text, _ in
            guard let id = (text as? String).flatMap(UUID.init(uuidString:)) else { return }
            DispatchQueue.main.async {
                if let target = model.tabs.firstIndex(where: { $0 === tab }) { model.moveTab(id, to: target) }
            }
        }
        return true
    }
}
