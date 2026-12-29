import SwiftUI

/// Compact floating Liquid Glass capsule shown when the browser is minimized.
/// Sized tightly to its content (never stretching full-width across chat messages) and hidden while typing.
struct BrowserMinimizedPill: View {
    @ObservedObject var runtime: BrowserRuntime
    @State private var keyboardVisible = false
    @State private var confirmingClose = false

    /// What the pill takes from the chat on screen. Opening and leaving a chat does not change the browser, so it is
    /// looked up while the pill is there.
    @State private var canInsertInChat = false
    @State private var duplicatesOpenChatWatchBar = false

    private var inRoom: Bool { runtime.roomPlace == .here && runtime.watch.phase.isActive }

    private func title(of tab: BrowserTab) -> String {
        if inRoom { return Strings.Browser.watchActiveTabBadge }
        if tab.isPrivate { return Strings.Browser.privateTabs }
        return tab.displayHost.isEmpty ? tab.displayTitle : tab.displayHost
    }

    private func readOpenChat() {
        let canInsert = runtime.canInsertActiveTabInCurrentChat
        if canInsertInChat != canInsert { canInsertInChat = canInsert }
        let duplicates = ChatRuntime.shared.session?.store.selected.map { runtime.isInWatchRoom(of: $0.id) } ?? false
        if duplicatesOpenChatWatchBar != duplicates { duplicatesOpenChatWatchBar = duplicates }
    }

    var body: some View {
        Group {
            if runtime.isMinimized, let tab = runtime.activeTab, !keyboardVisible, !duplicatesOpenChatWatchBar {
                HStack(spacing: 2) {
                    Button {
                        runtime.restore()
                    } label: {
                        HStack(spacing: 8) {
                            ZStack(alignment: .topTrailing) {
                                Group {
                                    // Over the chats a private tab says only that it is one.
                                    if tab.isPrivate {
                                        Image(systemName: "eye.slash")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(Color(uiColor: .pairxText))
                                    } else if tab.url != nil {
                                        BrowserSiteIconView(
                                            icon: runtime.favicon(for: tab),
                                            title: tab.displayTitle,
                                            host: tab.displayHost,
                                            size: 20,
                                            cornerRadius: 5,
                                            font: .caption2.weight(.bold)
                                        )
                                    } else {
                                        PairxGlyph.image("pairx.browser", size: 15)
                                            .foregroundStyle(Color(uiColor: .pairxText))
                                    }
                                }
                            }
                            .accessibilityHidden(true)

                            Text(title(of: tab))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .pairxText))
                                .lineLimit(1)
                                .truncationMode(inRoom || tab.isPrivate || tab.displayHost.isEmpty ? .tail : .head)
                                .frame(maxWidth: 140, alignment: .leading)

                            if runtime.tabs.count > 1 {
                                Text("\(runtime.tabs.count)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color(uiColor: .pairxOnAccentFill))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color(uiColor: .pairxAccentFill), in: Capsule())
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 4)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if canInsertInChat {
                        Button {
                            _ = runtime.insertActiveTabInCurrentChat()
                        } label: {
                            Image(systemName: "paperplane.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .pairxText))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Strings.Browser.sendTabToCurrentChat)
                    }

                    Button {
                        // One tap must not cost a dozen open pages.
                        if runtime.tabs.count > 1 { confirmingClose = true } else { runtime.closeAllTabs() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Strings.Browser.closeAllTabs)
                    .confirmationDialog(Strings.Browser.tabsCount(runtime.tabs.count), isPresented: $confirmingClose, titleVisibility: .visible) {
                        Button(Strings.Browser.closeAllTabs, role: .destructive) { runtime.closeAllTabs() }
                        Button(Strings.Common.cancel, role: .cancel) {}
                    }
                }
                .padding(.trailing, 2)
                .frame(minHeight: 44)
                // It lies over the chats: past this size it would cover them and still not hold its own text.
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .modifier(MinimizedPillSurface())
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: runtime.isMinimized) {
            while runtime.isMinimized, !Task.isCancelled {
                readOpenChat()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
    }
}

private struct MinimizedPillSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
        }
    }
}
