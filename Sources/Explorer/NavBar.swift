import AppKit
import ExplorerCore
import SwiftUI

/// Back / forward / up / refresh, the address bar and the search box.
struct NavBar: View {
    let state: BrowserState

    var body: some View {
        HStack(spacing: 4) {
            NavButton(symbol: "arrow.left", help: "Back (⌥←)", disabled: state.backStack.isEmpty) { state.goBack() }
            NavButton(symbol: "arrow.right", help: "Forward (⌥→)", disabled: state.forwardStack.isEmpty) { state.goForward() }
            NavButton(symbol: "arrow.up", help: "Up to parent folder (⌥↑)", disabled: !state.canGoUp) { state.goUp() }
            NavButton(symbol: "arrow.clockwise", help: "Refresh (F5)") { state.reload() }
            AddressBar(state: state)
                .padding(.leading, 4)
            SearchBox(state: state)
                .frame(width: 230)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

struct NavButton: View {
    let symbol: String
    let help: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .disabled(disabled)
        .help(help)
    }
}

struct HoverButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration)
    }

    private struct HoverBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering && enabled ? 0.07 : 0)))
                )
                .onHover { hovering = $0 }
        }
    }
}

struct FieldChrome: ViewModifier {
    var focused = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(focused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: focused ? 1.5 : 1)
            )
    }
}

struct Crumb: Hashable {
    let url: URL
    let name: String

    /// The path as clickable parts, starting at your home folder or the disk.
    static func make(for url: URL) -> [Crumb] {
        let home = FileManager.default.homeDirectoryForCurrentUser.normalizedFileURL.path
        var parts: [Crumb] = []
        var u = url.normalizedFileURL
        while true {
            parts.insert(Crumb(url: u, name: FileManager.default.displayName(atPath: u.path)), at: 0)
            let isVolume = (try? u.resourceValues(forKeys: [.isVolumeKey]))?.isVolume ?? false
            if u.path == home || u.path == "/" || isVolume { break }
            let parent = u.deletingLastPathComponent().normalizedFileURL
            if parent == u { break }
            u = parent
        }
        return parts
    }
}

struct AddressBar: View {
    let state: BrowserState
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if state.isHomePage {
                Image(systemName: "house").frame(width: 16, height: 16)
            } else {
                Image(nsImage: IconCache.icon(for: state.current))
            }
            if state.isEditingAddress {
                TextField("Address", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        let typed = text
                        state.isEditingAddress = false
                        state.go(toPath: typed)
                    }
                    .onExitCommand {
                        state.isEditingAddress = false
                        state.listFocusRequest += 1
                    }
                    .onAppear {
                        text = state.current.path
                        DispatchQueue.main.async { focused = true }
                    }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused { state.isEditingAddress = false }
                    }
            } else {
                if state.isHomePage {
                    Button("Home") { state.showHome() }
                        .buttonStyle(HoverButtonStyle())
                } else {
                    breadcrumbs.layoutPriority(1)
                }
                // Clicking the empty part of the bar lets you type a path, like Explorer.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { state.isEditingAddress = true }
            }
        }
        .modifier(FieldChrome(focused: state.isEditingAddress))
        .help("Click an empty spot (or press ⌘L) to type a path")
    }

    private var breadcrumbs: some View {
        let crumbs = Crumb.make(for: state.current)
        // Show as many parts as fit; drop parts from the left when the window is narrow.
        return ViewThatFits(in: .horizontal) {
            ForEach(0..<crumbs.count, id: \.self) { dropped in
                crumbRow(Array(crumbs.dropFirst(dropped)), truncated: dropped > 0)
            }
        }
    }

    private func crumbRow(_ crumbs: [Crumb], truncated: Bool) -> some View {
        HStack(spacing: 1) {
            if truncated {
                Text("…").foregroundStyle(.secondary)
                chevron
            }
            ForEach(Array(crumbs.enumerated()), id: \.element) { index, crumb in
                Button { state.navigate(to: crumb.url) } label: {
                    Text(crumb.name)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                }
                .buttonStyle(HoverButtonStyle())
                .folderDropTarget(crumb.url, state: state)
                if index < crumbs.count - 1 { chevron }
            }
        }
        .fixedSize()
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

struct SearchBox: View {
    let state: BrowserState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search \(state.isHomePage ? "Home" : FileManager.default.displayName(atPath: state.current.path))", text: state.searchBinding)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { state.listFocusRequest += 1 }
                .onExitCommand {
                    state.cancelSearch()
                    state.listFocusRequest += 1
                }
            if state.isSearching {
                ProgressView().controlSize(.mini)
            }
            if !state.searchText.isEmpty {
                Button { state.cancelSearch() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .modifier(FieldChrome(focused: focused))
        .onChange(of: state.searchFocusRequest) { focused = true }
    }
}
