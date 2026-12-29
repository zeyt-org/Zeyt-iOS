import SwiftUI

/// Floats over the top of the page for as long as the person is in a Watch Together room: what is going on there, and
/// the way out. The page starts below it and scrolls under its glass. On a tab that is not the room's it also leads back.
struct BrowserWatchStrip: View {
    @ObservedObject var runtime: BrowserRuntime

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme

    /// The glass takes the tone of the page under it, as the bar at the bottom does. By itself it would take that of the
    /// status bar above, which stays with the app's theme.
    private var glassScheme: ColorScheme {
        guard runtime.activeTab?.url != nil, let page = runtime.activePageTopColor else { return scheme }
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        var white: CGFloat = 0, alpha: CGFloat = 0
        guard page.resolvedColor(with: traits).getWhite(&white, alpha: &alpha), alpha > 0.1 else { return scheme }
        return white > 0.5 ? .light : .dark
    }

    var body: some View {
        BrowserGlassGroup(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    headline
                    Spacer(minLength: 0)
                    exit
                }
                if runtime.roomPlace == .elsewhere { wayBack }
            }
        }
        // It covers the page: past this size a long press shows the words large instead.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .environment(\.colorScheme, glassScheme)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private var headline: some View {
        Button {
            runtime.showingWatchSheet = true
        } label: {
            HStack(spacing: 6) {
                Text(runtime.watchHeadline)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .multilineTextAlignment(.leading)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(BrowserGlassCard(cornerRadius: 22))
        .accessibilityLabel(runtime.watchHeadline)
        .accessibilityHint(Strings.Browser.watchParticipants)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityShowsLargeContentViewer { Text(runtime.watchHeadline) }
    }

    private var exit: some View {
        BrowserWatchExitButton(runtime: runtime) {
            Text(Strings.Browser.watchExit)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(uiColor: .pairxText))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(BrowserGlassCapsule())
        .accessibilityShowsLargeContentViewer { Text(Strings.Browser.watchExit) }
    }

    private var wayBack: some View {
        Button {
            runtime.returnToRoomTab()
        } label: {
            Label(Strings.Browser.watchBackToRoom, systemImage: "arrow.uturn.backward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(uiColor: .pairxText))
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(BrowserGlassCard(cornerRadius: 22))
        .accessibilityShowsLargeContentViewer()
    }
}

extension View {
    /// The room's floating top, measured: what lies under it starts that much lower.
    func measuresHeight(_ height: Binding<CGFloat>) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { height.wrappedValue = proxy.size.height }
                    .onChange(of: proxy.size.height) { height.wrappedValue = $0 }
            }
        )
    }

    /// For the browser's own pages; a web page gets the same through its safe area.
    func startsBelow(_ height: CGFloat) -> some View {
        safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: height) }
    }
}
