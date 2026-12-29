import SwiftUI

extension BrowserRuntime {
    /// The room's tab without a page, for someone who cannot choose one: all there is to do is wait.
    var waitsForWatchPage: Bool {
        roomPlace == .here && watch.phase.isActive && activeTab?.url == nil && !watch.canNavigate
    }
}

/// The room's tab while there is no page in it: what to watch is chosen here, or whom to wait for.
struct BrowserWatchEmptyRoom: View {
    @ObservedObject var runtime: BrowserRuntime
    let openURL: (URL) -> Void
    let focusAddress: () -> Void

    private var recent: [BrowserHistoryEntry] { Array(runtime.recentHistory.prefix(5)) }

    var body: some View {
        Group {
            if runtime.waitsForWatchPage { waiting } else { choosing }
        }
        .background(Color(uiColor: .appBackground))
    }

    // MARK: - Choosing

    private var choosing: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(spacing: 16) {
                    Text(Strings.Browser.watchChoosePage)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                    addressField
                }
                if !recent.isEmpty { recentPages }
            }
            .padding(.horizontal, 18)
            .padding(.top, 32)
            .padding(.bottom, 104)
        }
        .onAppear { runtime.prefetchFavicons(for: recent.map(\.url)) }
    }

    private var addressField: some View {
        Button(action: focusAddress) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .accessibilityHidden(true)
                Text(Strings.Browser.watchStartField)
                    .font(.body)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Color(uiColor: .pairxMuted))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var recentPages: some View {
        ProfileGroup(Strings.Browser.watchStartRecent) {
            ForEach(Array(recent.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { ProfileDivider() }
                Button {
                    openURL(entry.url)
                } label: {
                    HStack(spacing: 12) {
                        BrowserSiteIconView(
                            icon: runtime.favicon(forHost: entry.displayHost),
                            title: entry.displayTitle,
                            host: entry.displayHost,
                            size: 32,
                            cornerRadius: 9,
                            font: .subheadline.weight(.semibold)
                        )
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.displayTitle)
                                .font(.body)
                                .foregroundStyle(Color(uiColor: .pairxText))
                                .lineLimit(1)
                            Text(entry.displayHost)
                                .font(.caption)
                                .foregroundStyle(Color(uiColor: .pairxMuted))
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Waiting

    /// Connecting, or the room's page is on its way here.
    private var isLoading: Bool { runtime.watch.room == nil || runtime.watch.pageURL != nil }
    private var waitingText: String {
        runtime.watch.phase == .connected && runtime.watch.pageURL != nil ? Strings.Browser.watchSyncingPage : runtime.watchHeadline
    }

    private var waiting: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    if isLoading {
                        ProgressView().accessibilityHidden(true)
                    } else {
                        PairxGlyph.image("pairx.browser", size: 44)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .accessibilityHidden(true)
                    }
                    Text(waitingText)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
