import SwiftUI
import UIKit

/// Top half-screen browser pane rendered directly above live Zeyt Messenger in `AppShell`
/// when `BrowserRuntime.isSplitMode` is active. Zero overlays on top of webpage or chat.
struct BrowserSplitPane: View {
    @ObservedObject var runtime: BrowserRuntime
    let totalHeight: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var dragStartFraction: CGFloat?
    @State private var liveDragFraction: CGFloat?
    @State private var keyboardVisible = false
    @State private var stripHeight: CGFloat = 56

    private var activeTab: BrowserTab? { runtime.activeTab }
    private var inRoom: Bool { runtime.roomPlace == .here && runtime.watch.phase.isActive }
    private var topCover: CGFloat { runtime.watch.phase.isActive ? stripHeight : 0 }

    private var effectiveFraction: CGFloat {
        keyboardVisible ? min(runtime.splitFraction, 0.28) : runtime.splitFraction
    }

    private var paneHeight: CGFloat {
        let fraction = liveDragFraction ?? effectiveFraction
        let raw = totalHeight * fraction
        return min(max(raw, totalHeight * 0.20), totalHeight * 0.74)
    }

    private let handleHeight: CGFloat = 44

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Color(uiColor: activeTab?.url != nil ? (runtime.activePageTopColor ?? .appBackground) : .appBackground)

                if let tab = activeTab {
                    if let error = tab.errorMessage {
                        BrowserErrorView(runtime: runtime, tab: tab, message: error, compact: true)
                            .startsBelow(topCover)
                    } else if tab.url != nil {
                        BrowserWebHostView(runtime: runtime, tab: tab, topInset: topCover)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if inRoom {
                        BrowserWatchEmptyRoom(
                            runtime: runtime,
                            openURL: { url in runtime.navigateActiveTab(to: url) },
                            focusAddress: { runtime.restore() }
                        )
                        .startsBelow(topCover)
                    } else {
                        BrowserStartPage(
                            runtime: runtime,
                            isPrivate: tab.isPrivate,
                            openURL: { url in runtime.navigateActiveTab(to: url) },
                            focusAddress: { runtime.restore() },
                            openHistory: { runtime.library = .history }
                        )
                        .startsBelow(topCover)
                    }
                }

                BrowserLoadingLine(tab: activeTab)

                VStack(spacing: 6) {
                    if runtime.watch.phase.isActive {
                        BrowserWatchStrip(runtime: runtime)
                            .measuresHeight($stripHeight)
                            .transition(.opacity)
                    }

                    BrowserCallCapsule(horizontalPadding: 10)
                        .padding(.top, 6)

                    BrowserBlockedLinkNotice(runtime: runtime)

                    if let toast = runtime.toast {
                        Text(toast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .pairxText))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .modifier(BrowserGlassCapsule())
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
            }
            .frame(height: max(120, paneHeight - handleHeight))
            .clipped()

            splitHandleBar
        }
        .background(Color(uiColor: .appBackground))
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 8, y: 2)
        .modifier(BrowserPresentations(runtime: runtime))
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: keyboardVisible)
        .onDisappear {
            liveDragFraction = nil
            dragStartFraction = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
    }

    /// Sleek 44pt bar with centered drag handle and compact PiP/expand controls (all >= 44pt hit targets).
    private var splitHandleBar: some View {
        HStack(spacing: 4) {
            if let tab = activeTab {
                HStack(spacing: 4) {
                    BrowserConnectionMark(tab: tab)
                    Text(tab.displayHost.isEmpty ? Strings.Browser.title : tab.displayHost)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tab.displayHost.isEmpty ? Strings.Browser.title : tab.displayHost)
                    .accessibilityValue(tab.connectionDescription)
                    .padding(.leading, 8)
                    .frame(maxWidth: 118, alignment: .leading)
            }

            Spacer(minLength: 4)

            Capsule()
                .fill(Color(uiColor: .pairxMuted).opacity(0.45))
                .frame(width: 38, height: 4)
                .accessibilityHidden(true)

            Spacer(minLength: 4)

            HStack(spacing: 0) {
                if runtime.activeTabHasVideo, !inRoom {
                    Button {
                        runtime.requestPictureInPicture()
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .pairxText))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Strings.Browser.watchPip)
                }

                Button {
                    runtime.restore()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Strings.Browser.fullScreen)

                Button {
                    runtime.minimize()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Strings.Browser.minimize)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 44)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .background(Color(uiColor: .pairxSurface))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(uiColor: .separator).opacity(0.35))
                .frame(height: 0.5)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStartFraction ?? effectiveFraction
                    if dragStartFraction == nil { dragStartFraction = start }
                    let deltaFraction = value.translation.height / max(totalHeight, 1)
                    let clamped = min(max(start + deltaFraction, 0.18), 0.76)
                    var tx = Transaction()
                    tx.animation = nil
                    withTransaction(tx) {
                        liveDragFraction = clamped
                    }
                }
                .onEnded { value in
                    let start = dragStartFraction ?? effectiveFraction
                    let finalFraction = start + value.translation.height / max(totalHeight, 1)
                    if finalFraction > 0.68 || value.predictedEndTranslation.height > 220 {
                        liveDragFraction = nil
                        dragStartFraction = nil
                        runtime.restore()
                    } else if finalFraction < 0.22 || value.predictedEndTranslation.height < -180 {
                        liveDragFraction = nil
                        dragStartFraction = nil
                        runtime.minimize()
                    } else {
                        let settled = min(max(finalFraction, 0.26), 0.66)
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            runtime.splitFraction = settled
                            liveDragFraction = nil
                            dragStartFraction = nil
                        }
                    }
                }
        )
    }
}
