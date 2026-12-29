import SwiftUI

/// Classic browser start page shown inside a new tab (logo + search pill + 4-column Favorites grid + Recent).
struct BrowserStartPage: View {
    @ObservedObject var runtime: BrowserRuntime
    let isPrivate: Bool
    let openURL: (URL) -> Void
    let focusAddress: () -> Void
    let openHistory: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: typeSize.isAccessibilitySize ? 3 : 4)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                heroSection
                    .padding(.top, 28)

                if !runtime.bookmarks.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(Strings.Browser.bookmarks)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .pairxText))
                            .padding(.horizontal, 4)

                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(runtime.bookmarks.prefix(8)) { bookmark in
                                favoriteTile(bookmark)
                            }
                        }
                    }
                }

                if !isPrivate, !runtime.recentHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(Strings.Browser.recent)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .pairxText))
                            Spacer(minLength: 0)
                            Button(Strings.Browser.history) {
                                openHistory()
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                        }
                        .padding(.horizontal, 4)

                        ProfileGroup {
                            ForEach(Array(runtime.recentHistory.prefix(5).enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { ProfileDivider() }
                                Button {
                                    openURL(entry.url)
                                } label: {
                                    HStack(spacing: 12) {
                                        siteMonogram(title: entry.displayTitle, host: entry.displayHost, size: 32, cornerRadius: 9, font: .subheadline.weight(.semibold))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.displayTitle)
                                                .font(.body)
                                                .foregroundStyle(Color(uiColor: .pairxText))
                                                .lineLimit(1)
                                            Text(entry.displayHost)
                                    .truncationMode(.head)
                                                .font(.caption)
                                                .foregroundStyle(Color(uiColor: .pairxMuted))
                                                .lineLimit(1)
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
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 24)
            .padding(.bottom, 104)
        }
        .background(Color(uiColor: .appBackground))
        .onAppear {
            guard !isPrivate else { return }
            let urls = runtime.bookmarks.prefix(8).map(\.url) + runtime.recentHistory.prefix(5).map(\.url)
            runtime.prefetchFavicons(for: urls)
        }
    }

    private var heroSection: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Group {
                    if isPrivate {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 44, weight: .medium))
                    } else {
                        PairxGlyph.image("pairx.browser", size: 48)
                    }
                }
                .foregroundStyle(Color(uiColor: .pairxText))
                .accessibilityHidden(true)

                Text(isPrivate ? Strings.Browser.privateTabs : Strings.Browser.brandTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Color(uiColor: .pairxText))

                if isPrivate {
                    Text(Strings.Browser.privateNote)
                        .font(.footnote)
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
            }

            // Classic browser start-page search pill; tapping focuses the address/search field.
            Button(action: focusAddress) {
                HStack(spacing: 10) {
                    Image(systemName: isPrivate ? "eye.slash" : "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                        .accessibilityHidden(true)
                    // The engine's name stands there only while the words fit whole beside it.
                    ViewThatFits(in: .horizontal) {
                        if let engine = runtime.searchEngine {
                            HStack(spacing: 10) {
                                searchPlaceholder.fixedSize()
                                Spacer(minLength: 0)
                                Text(engine.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color(uiColor: .pairxMuted))
                                    .fixedSize()
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color(uiColor: .appBackground), in: Capsule())
                            }
                        }
                        searchPlaceholder
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 48)
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var searchPlaceholder: some View {
        Text(Strings.Browser.addressPlaceholder)
            .font(.body)
            .foregroundStyle(Color(uiColor: .pairxMuted))
    }

    private func favoriteTile(_ bookmark: BrowserBookmark) -> some View {
        Button {
            openURL(bookmark.url)
        } label: {
            VStack(spacing: 7) {
                siteMonogram(title: bookmark.displayTitle, host: bookmark.displayHost, size: 58, cornerRadius: 15, font: .title2.weight(.semibold))
                Text(bookmark.displayTitle)
                    .font(.caption)
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                runtime.removeBookmark(bookmark.id)
            } label: {
                Label(Strings.Browser.removeBookmark, systemImage: "bookmark.slash")
            }
        }
    }

    private func siteMonogram(title: String, host: String, size: CGFloat, cornerRadius: CGFloat, font: Font) -> some View {
        BrowserSiteIconView(
            icon: runtime.favicon(forHost: host),
            title: title,
            host: host,
            size: size,
            cornerRadius: cornerRadius,
            font: font
        )
    }
}

enum BrowserLibrarySection: Int, Identifiable {
    case bookmarks, history
    var id: Int { rawValue }
}

/// Sheet showing saved bookmarks and local browsing history with search and one-tap clearing.
struct BrowserLibrarySheet: View {
    @ObservedObject var runtime: BrowserRuntime
    let openURL: (URL) -> Void
    let close: () -> Void

    @State private var selected: BrowserLibrarySection
    @State private var query = ""
    @State private var confirmClearHistory = false

    init(runtime: BrowserRuntime, section: BrowserLibrarySection = .bookmarks, openURL: @escaping (URL) -> Void, close: @escaping () -> Void) {
        self.runtime = runtime
        self.openURL = openURL
        self.close = close
        _selected = State(initialValue: section)
    }

    private var filteredBookmarks: [BrowserBookmark] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return runtime.bookmarks }
        return runtime.bookmarks.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(term)
                || $0.displayHost.localizedCaseInsensitiveContains(term)
        }
    }

    private var filteredHistory: [BrowserHistoryEntry] {
        runtime.filteredHistory(query: query)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $selected) {
                    Text(Strings.Browser.bookmarks).tag(BrowserLibrarySection.bookmarks)
                    Text(Strings.Browser.history).tag(BrowserLibrarySection.history)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                Group {
                    switch selected {
                    case .bookmarks: bookmarksList
                    case .history: historyList
                    }
                }
            }
            .background(Color(uiColor: .appBackground).ignoresSafeArea())
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.ChatList.search)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(selected == .bookmarks ? Strings.Browser.bookmarks : Strings.Browser.history)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                    }
                    .tint(.primary)
                    .accessibilityLabel(Strings.Common.close)
                }
                if selected == .history, !runtime.history.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(Strings.Browser.clearHistory, role: .destructive) {
                            confirmClearHistory = true
                        }
                        .foregroundStyle(.red)
                    }
                }
            }
            .confirmationDialog(Strings.Browser.clearHistory, isPresented: $confirmClearHistory, titleVisibility: .visible) {
                Button(Strings.Browser.clearHistory, role: .destructive) {
                    runtime.clearHistory()
                }
                Button(Strings.Common.cancel, role: .cancel) {}
            } message: {
                Text(Strings.Browser.clearHistoryConfirm)
            }
            .onAppear {
                let urls = runtime.bookmarks.prefix(12).map(\.url) + runtime.history.prefix(12).map(\.url)
                runtime.prefetchFavicons(for: urls)
            }
        }
    }

    @ViewBuilder
    private var bookmarksList: some View {
        if filteredBookmarks.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "bookmark")
                    .font(.largeTitle)
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .accessibilityHidden(true)
                Text(runtime.bookmarks.isEmpty ? Strings.Browser.noBookmarks : Strings.Common.nothingFound)
                    .font(.headline)
                    .foregroundStyle(Color(uiColor: .pairxText))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(filteredBookmarks) { item in
                    Button {
                        openURL(item.url)
                        close()
                    } label: {
                        HStack(spacing: 12) {
                            BrowserSiteIconView(
                                icon: runtime.favicon(forHost: item.displayHost),
                                title: item.displayTitle,
                                host: item.displayHost,
                                size: 32,
                                cornerRadius: 8,
                                font: .footnote.weight(.semibold)
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayTitle)
                                    .font(.body)
                                    .foregroundStyle(Color(uiColor: .pairxText))
                                    .lineLimit(1)
                                Text(item.displayHost)
                                    .truncationMode(.head)
                                    .font(.caption)
                                    .foregroundStyle(Color(uiColor: .pairxMuted))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            runtime.removeBookmark(item.id)
                        } label: {
                            Label(Strings.Common.delete, systemImage: "trash")
                        }
                    }
                }
                .pairxRows()
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private var historyList: some View {
        if filteredHistory.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "clock")
                    .font(.largeTitle)
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .accessibilityHidden(true)
                Text(runtime.history.isEmpty ? Strings.Browser.noHistory : Strings.Common.nothingFound)
                    .font(.headline)
                    .foregroundStyle(Color(uiColor: .pairxText))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(filteredHistory) { entry in
                    Button {
                        openURL(entry.url)
                        close()
                    } label: {
                        HStack(spacing: 12) {
                            BrowserSiteIconView(
                                icon: runtime.favicon(forHost: entry.displayHost),
                                title: entry.displayTitle,
                                host: entry.displayHost,
                                size: 32,
                                cornerRadius: 8,
                                font: .footnote.weight(.semibold)
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.displayTitle)
                                    .font(.body)
                                    .foregroundStyle(Color(uiColor: .pairxText))
                                    .lineLimit(1)
                                Text(entry.displayHost)
                                    .truncationMode(.head)
                                    .font(.caption)
                                    .foregroundStyle(Color(uiColor: .pairxMuted))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            runtime.removeHistoryEntry(entry.id)
                        } label: {
                            Label(Strings.Common.delete, systemImage: "trash")
                        }
                    }
                }
                .pairxRows()
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }
}
