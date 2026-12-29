import SwiftUI
import UIKit

/// Full-screen built-in browser sheet: clean edge-to-edge web content, zero top buttons,
/// Safari iOS 26–27 compact bottom Liquid Glass bar, and full-screen Tabs Overview.
struct BrowserSheet: View {
    @ObservedObject var runtime: BrowserRuntime
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var addressText = ""
    @State private var editingAddress = false
    @State private var suggestionsContentHeight: CGFloat = 0
    @FocusState private var addressFocused: Bool

    @State private var showingTabs = false
    @State private var showingSettings = false
    @State private var systemShareURL: URL?
    @State private var watchStripHeight: CGFloat = 56

    private var activeTab: BrowserTab? { runtime.activeTab }
    /// What the room's strip covers of the page.
    private var topCover: CGFloat { runtime.watch.phase.isActive ? watchStripHeight : 0 }
    /// The room is running and this tab is its own.
    private var inRoom: Bool { runtime.roomPlace == .here && runtime.watch.phase.isActive }
    private var isCompact: Bool { runtime.isChromeCompact && !editingAddress && activeTab?.url != nil }
    private var minimizeProgress: CGFloat { min(max(runtime.twoFingerMinimizeProgress, 0), 1) }
    private var minimizeScale: CGFloat { reduceMotion ? 1.0 : (1.0 - minimizeProgress * 0.06) }
    private var minimizeOffsetY: CGFloat { reduceMotion ? 0 : (minimizeProgress * 52) }
    private var minimizeCornerRadius: CGFloat { minimizeProgress * 34 }
    private var minimizeOpacity: Double { reduceMotion ? (1.0 - Double(minimizeProgress) * 0.14) : 1.0 }
    private var chromeAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.86)
    }
    private var nonWebViewTwoFingerEnabled: Bool {
        !editingAddress && (activeTab?.url == nil || activeTab?.errorMessage != nil)
    }

    /// Uses the webpage's reported top color only when its brightness preserves status-bar legibility
    /// in the active Light/Dark theme; otherwise falls back cleanly to `.appBackground`.
    private var pageTopBackgroundColor: UIColor {
        guard activeTab?.url != nil, let pageColor = runtime.activePageTopColor else {
            return .appBackground
        }
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let resolved = pageColor.resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a), a > 0.1 else {
            return .appBackground
        }
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        if scheme == .dark && luminance > 0.55 { return .appBackground }
        if scheme == .light && luminance < 0.35 { return .appBackground }
        return pageColor
    }

    var body: some View {
        ZStack {
            // Match the status bar area cleanly to the webpage's own theme/background color (Safari style).
            Color(uiColor: pageTopBackgroundColor)
                .ignoresSafeArea()

            // Respect top safe area so fixed/sticky webpage headers never collide with status bar; edge-to-edge at bottom.
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(edges: .bottom)

            // Floating over the page: the room's strip and transient notices at the top, the Liquid Glass bar at the bottom.
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    if runtime.watch.phase.isActive {
                        BrowserWatchStrip(runtime: runtime)
                            .measuresHeight($watchStripHeight)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    topStatusStrip
                }
                // Over the capsules and the notices, not above them: a page that loads does not push them down and back.
                .overlay(alignment: .top) { BrowserLoadingLine(tab: activeTab) }
                Spacer(minLength: 0)
                bottomChrome
            }
            // The bar follows the keyboard only for its own field. For a field of the page it stays under the keyboard,
            // instead of lying over the line being typed.
            .ignoresSafeArea(.keyboard, edges: editingAddress ? [] : .bottom)
        }
        .background(
            BrowserTwoFingerMinimizeInstaller(
                isEnabled: nonWebViewTwoFingerEnabled,
                onProgress: { progress in
                    if runtime.twoFingerMinimizeProgress != progress {
                        runtime.twoFingerMinimizeProgress = progress
                    }
                },
                onCommit: {
                    runtime.twoFingerMinimizeProgress = 0
                    runtime.minimize()
                }
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
        .mask(
            RoundedRectangle(cornerRadius: minimizeCornerRadius, style: .continuous)
                .ignoresSafeArea()
        )
        .scaleEffect(minimizeScale)
        .offset(y: minimizeOffsetY)
        .opacity(minimizeOpacity)
        .shadow(
            color: Color.black.opacity(Double(minimizeProgress) * 0.24),
            radius: 18 * minimizeProgress,
            y: 6 * minimizeProgress
        )
        .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.88), value: runtime.twoFingerMinimizeProgress)
        .animation(chromeAnimation, value: editingAddress)
        .animation(chromeAnimation, value: isCompact)
        .animation(chromeAnimation, value: activeTab?.canGoBack == true)
        .animation(chromeAnimation, value: activeTab?.canGoForward == true)
        .animation(chromeAnimation, value: runtime.watch.phase.isActive)
        .animation(chromeAnimation, value: runtime.roomPlace)
        .animation(.easeInOut(duration: 0.2), value: runtime.toast)
        // VoiceOver stays in the browser: the chats are still there below it.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(named: Strings.Browser.minimizeAction) {
            runtime.minimize()
        }
        .fullScreenCover(isPresented: $showingTabs) {
            BrowserTabsOverview(
                runtime: runtime,
                close: { showingTabs = false }
            )
            .preferredColorScheme(scheme)
            .environment(\.locale, AppLanguage.locale)
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                ScrollView {
                    BrowserSettingsPage(runtime: runtime)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, 32)
                }
                .background(Color(uiColor: .appBackground).ignoresSafeArea())
                .navigationTitle(Strings.Browser.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { showingSettings = false } label: {
                            Image(systemName: "xmark")
                        }
                        .tint(.primary)
                        .accessibilityLabel(Strings.Common.close)
                    }
                }
            }
            .pairxTint()
            .preferredColorScheme(scheme)
        }
        .modifier(BrowserPresentations(runtime: runtime))
        .sheet(item: Binding(
            get: { systemShareURL.map { ShareURLItem(url: $0) } },
            set: { if $0 == nil { systemShareURL = nil } }
        )) { item in
            BrowserActivitySheet(url: item.url)
        }
        .onChange(of: activeTab?.url) { _ in
            if !editingAddress { syncAddressFromActiveTab() }
        }
        .onChange(of: addressText) { newValue in
            // The page's own address, put there for editing, is not a question yet.
            if editingAddress, newValue != activeTab?.url?.absoluteString {
                runtime.updateSuggestions(for: newValue)
            } else {
                runtime.clearSuggestions()
            }
        }
        .onChange(of: editingAddress) { editing in
            if !editing {
                runtime.clearSuggestions()
            }
        }
        .onAppear {
            syncAddressFromActiveTab()
        }
        .onDisappear {
            runtime.clearSuggestions()
        }
    }

    // MARK: - Top Status Strip (Transient Only — No Persistent Buttons)

    @ViewBuilder
    private var topStatusStrip: some View {
        VStack(spacing: 6) {
            BrowserCallCapsule()
                .padding(.top, 4)

            if let fallbackURL = runtime.oauthFallbackURL {
                BrowserNoticeCard(text: Strings.Browser.oauthFallbackNote) {
                    runtime.oauthFallbackURL = nil
                    runtime.openExternal(fallbackURL)
                } close: {
                    runtime.oauthFallbackURL = nil
                }
            }

            BrowserBlockedLinkNotice(runtime: runtime)

            if let toast = runtime.toast {
                BrowserToast(message: toast)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Content Area

    @ViewBuilder
    private var contentArea: some View {
        if let tab = activeTab {
            if let error = tab.errorMessage {
                BrowserErrorView(runtime: runtime, tab: tab, message: error)
                    .startsBelow(topCover)
            } else if tab.url != nil {
                BrowserWebHostView(
                    runtime: runtime,
                    tab: tab,
                    topInset: topCover,
                    topColor: pageTopBackgroundColor,
                    bottomInset: 68
                )
            } else if inRoom {
                BrowserWatchEmptyRoom(
                    runtime: runtime,
                    openURL: { url in
                        editingAddress = false
                        addressFocused = false
                        runtime.navigateActiveTab(to: url)
                    },
                    focusAddress: { startEditingAddress() }
                )
                .startsBelow(topCover)
            } else {
                BrowserStartPage(
                    runtime: runtime,
                    isPrivate: tab.isPrivate,
                    openURL: { url in
                        editingAddress = false
                        addressFocused = false
                        runtime.navigateActiveTab(to: url)
                    },
                    focusAddress: { startEditingAddress() },
                    openHistory: { runtime.library = .history }
                )
                .startsBelow(topCover)
            }
        } else {
            BrowserStartPage(
                runtime: runtime,
                isPrivate: false,
                openURL: { url in runtime.navigateActiveTab(to: url) },
                focusAddress: { startEditingAddress() },
                openHistory: { runtime.library = .history }
            )
        }
    }

    // MARK: - Bottom Floating Liquid Glass Bar (Safari iOS 26–27 Style)

    private var bottomChrome: some View {
        VStack(spacing: 8) {
            if let completed = runtime.completedDownloadBanner, !editingAddress, !isCompact {
                completedDownloadPill(completed)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .gesture(
                        DragGesture(minimumDistance: 16).onEnded { value in
                            if value.translation.height > 16 { runtime.dismissCompletedDownloadBanner() }
                        }
                    )
            }

            if editingAddress && !runtime.suggestions.isEmpty {
                suggestionsCard
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            BrowserGlassGroup(spacing: 6) {
                if editingAddress {
                    editingAddressRow
                } else if isCompact {
                    minimizedScrollPill
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                } else {
                    compactFloatingRow
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, isCompact ? 2 : 6)
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: runtime.completedDownloadBanner?.id)
        .animation(.spring(response: 0.26, dampingFraction: 0.88), value: runtime.suggestions)
    }

    // MARK: - Floating Liquid Glass Suggestions Card

    private var suggestionsCard: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let maxCardHeight: CGFloat = 280
        let fallbackHeight = min(CGFloat(runtime.suggestions.count) * 52 + 8, maxCardHeight)
        let resolvedHeight = suggestionsContentHeight > 0
            ? min(suggestionsContentHeight, maxCardHeight)
            : fallbackHeight
        return ScrollView(.vertical, showsIndicators: suggestionsContentHeight > maxCardHeight) {
            suggestionsRows
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { suggestionsContentHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { newHeight in
                                if abs(suggestionsContentHeight - newHeight) > 0.5 {
                                    suggestionsContentHeight = newHeight
                                }
                            }
                    }
                )
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: resolvedHeight)
        .clipShape(shape)
        .modifier(BrowserGlassCard(cornerRadius: 22))
        .onDisappear { suggestionsContentHeight = 0 }
    }

    private var suggestionsRows: some View {
        VStack(spacing: 0) {
            ForEach(Array(runtime.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                suggestionRow(suggestion)
                if index < runtime.suggestions.count - 1 {
                    Divider()
                        .padding(.leading, 50)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func suggestionRow(_ suggestion: BrowserSuggestion) -> some View {
        HStack(spacing: 0) {
            Button {
                editingAddress = false
                addressFocused = false
                runtime.selectSuggestion(suggestion)
            } label: {
                HStack(spacing: 10) {
                    suggestionLeadingIcon(for: suggestion.kind)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color(uiColor: .pairxText))
                            .lineLimit(1)
                        if let subtitle = suggestion.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(Color(uiColor: .pairxMuted))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(.leading, 12)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                addressText = suggestion.fillText
            } label: {
                Image(systemName: "arrow.up.left")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Strings.Browser.suggestionFill)
        }
    }

    @ViewBuilder
    private func suggestionLeadingIcon(for kind: BrowserSuggestionKind) -> some View {
        switch kind {
        case .bookmark(_, let title, let host), .history(_, let title, let host):
            BrowserSiteIconView(
                icon: runtime.favicon(forHost: host),
                title: title,
                host: host,
                size: 28,
                cornerRadius: 7,
                font: .caption.weight(.semibold)
            )
        case .directURL:
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(uiColor: .pairxSurface))
                Image(systemName: "globe")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
        case .webQuery:
            Image(systemName: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(uiColor: .pairxMuted))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
    }

    private func completedDownloadPill(_ item: BrowserDownloadItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Color(uiColor: .pairxText))
                .accessibilityHidden(true)
            Text(item.fileName)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color(uiColor: .pairxText))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if runtime.canSaveToZeytFiles {
                Button {
                    runtime.dismissCompletedDownloadBanner()
                    Task { await runtime.saveDownloadToZeytFiles(item) }
                } label: {
                    Text(Strings.Browser.saveShort)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .pairxOnAccentFill))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .pairxAccentFill), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button {
                runtime.dismissCompletedDownloadBanner()
                runtime.pendingShareFile = item
            } label: {
                Text(Strings.Browser.sendToChatShort)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .pairxSurface), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                runtime.dismissCompletedDownloadBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Strings.Common.close)
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .frame(minHeight: 44)
        .modifier(BrowserGlassCapsule())
    }

    /// Ultra-compact centered Liquid Glass pill shown while scrolling down a webpage (>= 44pt vertical hit target).
    private var minimizedScrollPill: some View {
        Button {
            runtime.expandChrome()
        } label: {
            HStack(spacing: 6) {
                if let tab = activeTab { BrowserConnectionMark(tab: tab) }
                Text(collapsedAddressLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 34)
            .modifier(BrowserGlassCapsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(collapsedAddressLabel)
        .accessibilityValue(addressAccessibilityValue)
        .accessibilityAction(named: Strings.Browser.minimizeAction) {
            runtime.minimize()
        }
    }

    private var editingAddressRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: activeTab?.isPrivate == true ? "eye.slash" : "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .accessibilityHidden(true)
                TextField(Strings.Browser.addressPlaceholder, text: $addressText)
                    .font(.body)
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit { submitAddress() }
                    // As in Safari: the old address is selected, and the first letter replaces it.
                    .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                        guard let field = note.object as? UITextField else { return }
                        DispatchQueue.main.async { field.selectAll(nil) }
                    }
                if !addressText.isEmpty {
                    Button {
                        addressText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, -10)
                    .accessibilityLabel(Strings.Common.clear)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .modifier(BrowserGlassCapsule())

            Button {
                editingAddress = false
                addressFocused = false
                syncAddressFromActiveTab()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .frame(width: 46, height: 46)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(BrowserGlassCircle())
            .accessibilityLabel(Strings.Common.cancel)
        }
    }

    private var compactFloatingRow: some View {
        HStack(spacing: 6) {
            // Left floating nav capsule: shown only when Back or Forward is available (minimize via 2-finger swipe down or menu).
            if activeTab?.canGoBack == true || activeTab?.canGoForward == true {
                HStack(spacing: 0) {
                    if activeTab?.canGoBack == true {
                        floatingIconButton("chevron.backward", label: Strings.Browser.back, disabled: false) {
                            runtime.goBack()
                        }
                        .transition(.scale.combined(with: .opacity))
                    }
                    if activeTab?.canGoForward == true {
                        floatingIconButton("chevron.forward", label: Strings.Browser.forward, disabled: false) {
                            runtime.goForward()
                        }
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(minHeight: 46)
                .modifier(BrowserGlassCapsule())
                .transition(.scale.combined(with: .opacity))
            }

            // Center floating pill: Address / Search (tap left icon or long-press for actions, tap URL to edit, swipe horizontally for tabs, swipe up for tabs).
            HStack(spacing: 0) {
                Menu {
                    pageMenuContent
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .frame(minWidth: 44, minHeight: 46)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Strings.Browser.pageMenu)

                // While the host chooses there is no address of the room to type.
                if !runtime.waitsForWatchPage {
                    Button {
                        startEditingAddress()
                    } label: {
                        HStack(spacing: 4) {
                            if let tab = activeTab { BrowserConnectionMark(tab: tab) }
                            Text(collapsedAddressLabel)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(activeTab?.url != nil ? Color(uiColor: .pairxText) : Color(uiColor: .pairxMuted))
                                .lineLimit(1)
                                // The end of a host says whose it is; a made-up beginning must not push it out of sight.
                                .truncationMode(activeTab?.url != nil ? .head : .tail)
                            Spacer(minLength: 0)
                        }
                        .padding(.trailing, activeTab?.url == nil ? 12 : 0)
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(1)
                    .accessibilityValue(addressAccessibilityValue)
                    .accessibilityHint(Strings.Browser.minimizeGestureHint)
                    .accessibilityAction(named: Strings.Browser.minimizeAction) {
                        runtime.minimize()
                    }
                }

                if activeTab?.url != nil {
                    Button {
                        runtime.reloadOrStop()
                    } label: {
                        Image(systemName: activeTab?.isLoading == true ? "xmark" : "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .pairxText))
                            .frame(minWidth: 44, minHeight: 46)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(activeTab?.isLoading == true ? Strings.Browser.stop : Strings.Browser.reload)
                }
            }
            .padding(.horizontal, 2)
            .frame(minHeight: 46)
            .modifier(BrowserGlassCapsule())
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if abs(dx) > abs(dy) * 1.2 {
                            if dx < -36 {
                                _ = runtime.selectAdjacentTab(offset: 1)
                            } else if dx > 36 {
                                _ = runtime.selectAdjacentTab(offset: -1)
                            }
                        } else if dy < -32 {
                            runtime.captureSnapshotForActiveTab()
                            showingTabs = true
                        } else if dy > 36 {
                            runtime.minimize()
                        }
                    }
            )

            if runtime.waitsForWatchPage { Spacer(minLength: 0) }

            // Right quick action circle: the room's chat in Watch mode, Quick Share/Actions menu on pages, or Watch Together on Start Page.
            quickActionCircleButton

            // Rightmost floating circle: Tabs button.
            tabsCircleButton
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    @ViewBuilder
    private var quickActionCircleButton: some View {
        if inRoom {
            Button {
                runtime.openWatchChatAlongside()
            } label: {
                Image(systemName: "bubble.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .frame(width: 46, height: 46)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(BrowserGlassCircle())
            .accessibilityLabel(Strings.Browser.chatAlongside)
        } else if activeTab?.url != nil {
            Menu {
                quickShareMenuContent
            } label: {
                Image(systemName: "paperplane")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .frame(width: 46, height: 46)
                    .contentShape(Circle())
            }
            .modifier(BrowserGlassCircle())
            .accessibilityLabel(Strings.Browser.browserShareQuick)
        } else if activeTab?.isPrivate != true, runtime.roomPlace == .none {
            Button {
                runtime.showingWatchChatPicker = true
            } label: {
                Image(systemName: "person.2.wave.2")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .frame(width: 46, height: 46)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(BrowserGlassCircle())
            .accessibilityLabel(Strings.Browser.watchStartInChat)
        }
    }

    /// The paper plane: where the page goes — a chat, the notes, another app, a room, half of the screen beside a chat.
    @ViewBuilder
    private var quickShareMenuContent: some View {
        if let currentURL = activeTab?.url {
            let title = activeTab?.displayTitle ?? ""
            let origin = activeTab?.origin
            Section {
                if let origin {
                    Button {
                        runtime.presentReplySheet(url: currentURL, title: title, origin: origin)
                    } label: {
                        Label(
                            origin.messageID != nil ? Strings.Browser.replyInChat(origin.conversationName) : Strings.Browser.sendToOrigin(origin.conversationName),
                            systemImage: "arrowshape.turn.up.left"
                        )
                    }
                    Button {
                        runtime.insertIntoDraft(url: currentURL, origin: origin)
                    } label: {
                        Label(Strings.Browser.insertInDraft(origin.conversationName), systemImage: "text.insert")
                    }
                }
                Button {
                    runtime.pendingShareURL = runtime.cleanURLForSharing(currentURL)
                } label: {
                    Label(Strings.Browser.shareToChat, systemImage: "paperplane")
                }
                Button {
                    runtime.saveToNotes(currentURL, title: title)
                } label: {
                    Label(Strings.Browser.saveToNotes, systemImage: "bookmark")
                }
                Button {
                    runtime.copyLink(currentURL)
                } label: {
                    Label(Strings.Browser.copyLink, systemImage: "doc.on.doc")
                }
                Button {
                    systemShareURL = runtime.cleanURLForSharing(currentURL)
                } label: {
                    Label(Strings.Browser.shareSystem, systemImage: "square.and.arrow.up")
                }
            }
            Section {
                if activeTab?.isPrivate != true, !runtime.watch.phase.isActive {
                    Button {
                        if let origin = watchableOrigin {
                            runtime.openWatchStart(conversationID: origin.conversationID, conversationTitle: origin.conversationName)
                        } else {
                            runtime.showingWatchChatPicker = true
                        }
                    } label: {
                        Label(
                            watchableOrigin.map { Strings.Browser.watchInChat($0.conversationName) } ?? Strings.Browser.watchStartInChat,
                            systemImage: "person.2.wave.2"
                        )
                    }
                }
                // The room's chat has its own button beside the address.
                if !inRoom {
                    Button {
                        runtime.enterSplitMode(openChatOrigin: origin)
                    } label: {
                        Label(Strings.Browser.splitScreen, systemImage: "rectangle.split.1x2")
                    }
                }
            }
        }
    }

    /// The address bar's menu: the page itself, what the browser keeps, and the way out of it.
    @ViewBuilder
    private var pageMenuContent: some View {
        // In a room the paper plane's place is taken by the chat.
        if inRoom, activeTab?.url != nil {
            Section {
                Menu { quickShareMenuContent } label: {
                    Label(Strings.Browser.browserShareQuick, systemImage: "paperplane")
                }
            }
        }
        if let tab = activeTab, let currentURL = tab.url {
            Section {
                Button {
                    runtime.findOnPage()
                } label: {
                    Label(Strings.Browser.findOnPage, systemImage: "text.magnifyingglass")
                }
                .disabled(tab.errorMessage != nil)
                Button {
                    runtime.toggleActiveBookmark()
                } label: {
                    Label(
                        runtime.isActivePageBookmarked ? Strings.Browser.removeBookmark : Strings.Browser.addBookmark,
                        systemImage: runtime.isActivePageBookmarked ? "bookmark.slash" : "bookmark"
                    )
                }
                .disabled(!runtime.canBookmarkActivePage)
                if runtime.trackingProtectionEnabled, !tab.displayHost.isEmpty {
                    let protected = runtime.isProtectionActive(for: currentURL)
                    Button {
                        runtime.toggleProtectionForActiveSite()
                    } label: {
                        Label(
                            protected ? Strings.Browser.protectionDisableSite(tab.displayHost) : Strings.Browser.protectionEnableSite(tab.displayHost),
                            systemImage: protected ? "shield.slash" : "shield.lefthalf.filled"
                        )
                    }
                }
                // In a room it is on the room's sheet, with the sound.
                if runtime.activeTabHasVideo, !inRoom {
                    Button {
                        runtime.requestPictureInPicture()
                    } label: {
                        Label(Strings.Browser.watchPip, systemImage: "pip.enter")
                    }
                }
                Button {
                    runtime.openExternal(runtime.addressForSystemBrowser(tab) ?? currentURL)
                } label: {
                    Label(Strings.Browser.openInExternal, systemImage: "safari")
                }
            }
        }
        Section {
            Button {
                runtime.library = .bookmarks
            } label: {
                Label(Strings.Browser.library, systemImage: "book")
            }
            if !runtime.downloads.isEmpty {
                Button {
                    runtime.showingDownloads = true
                } label: {
                    Label(Strings.Browser.downloads, systemImage: "arrow.down.circle")
                }
            }
        }
        Section {
            if let origin = activeTab?.origin {
                Button {
                    runtime.returnToOrigin(origin)
                } label: {
                    Label(
                        origin.messageID != nil ? Strings.Browser.goToMessage(origin.conversationName) : Strings.Browser.returnToChat(origin.conversationName),
                        systemImage: "bubble.left"
                    )
                }
            }
            Button {
                runtime.minimize()
            } label: {
                Label(Strings.Browser.minimize, systemImage: "chevron.down")
            }
        }
    }

    /// The chat the page came from, when people can watch together there (not a bot's).
    private var watchableOrigin: BrowserOrigin? {
        guard let origin = activeTab?.origin, let store = ChatRuntime.shared.session?.store,
              let chat = store.conversations.first(where: { $0.id == origin.conversationID }), store.canWatchTogether(in: chat) else { return nil }
        return origin
    }

    private var addressAccessibilityValue: String {
        guard let tab = activeTab else { return "" }
        return [tab.isPrivate ? Strings.Browser.privateTabs : "", tab.url == nil ? "" : tab.connectionDescription]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var collapsedAddressLabel: String {
        guard let tab = activeTab, let url = tab.url else { return Strings.Browser.addressPlaceholder }
        let host = tab.displayHost
        return host.isEmpty ? url.absoluteString : host
    }

    private func floatingIconButton(_ systemImage: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(disabled ? Color(uiColor: .pairxMuted).opacity(0.4) : Color(uiColor: .pairxText))
                .frame(width: 44, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private var tabsCircleButton: some View {
        let count = max(runtime.tabs.count, 1)
        return Button {
            runtime.captureSnapshotForActiveTab()
            showingTabs = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(Color(uiColor: .pairxText), lineWidth: 1.6)
                    .frame(width: 20, height: 20)
                Text("\(count)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
            .frame(width: 46, height: 46)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(BrowserGlassCircle())
        .accessibilityLabel(Strings.Browser.tabsCount(count))
    }

    // MARK: - Helpers

    private func startEditingAddress() {
        runtime.expandChrome()
        runtime.clearSuggestions()
        addressText = activeTab?.url?.absoluteString ?? ""
        editingAddress = true
        DispatchQueue.main.async { addressFocused = true }
    }

    private func submitAddress() {
        let input = addressText
        editingAddress = false
        addressFocused = false
        runtime.clearSuggestions()
        runtime.submitAddress(input)
    }

    private func syncAddressFromActiveTab() {
        addressText = activeTab?.url?.absoluteString ?? ""
    }
}

/// A notice over the page with one thing to do about it.
struct BrowserNoticeCard: View {
    let text: String
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color(uiColor: .pairxText))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(Strings.Common.open, action: open)
                .glassButton(prominent: true)
                .controlSize(.small)
                .frame(minHeight: 44)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Strings.Common.close)
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .modifier(BrowserGlassCard())
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }
}

/// A link the page opened by itself: the person decides.
struct BrowserBlockedLinkNotice: View {
    @ObservedObject var runtime: BrowserRuntime

    var body: some View {
        if let link = runtime.blockedLink {
            BrowserNoticeCard(text: Strings.Browser.blockedOpen(BrowserAddress.displayHost(for: link.url))) {
                runtime.openBlockedLink()
            } close: {
                runtime.blockedLink = nil
            }
        }
    }
}

/// Why the page did not open, with another try and the way out to the system browser.
struct BrowserErrorView: View {
    @ObservedObject var runtime: BrowserRuntime
    let tab: BrowserTab
    let message: String
    var compact = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: compact ? 10 : 14) {
                    if !compact {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .accessibilityHidden(true)
                    }
                    Text(Strings.Browser.loadFailed)
                        .font(.headline)
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .accessibilityAddTraits(.isHeader)
                    if message != Strings.Browser.loadFailed {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                    }
                    Button(Strings.Common.retry) { runtime.reloadOrStop() }
                        .appButton(prominent: true)
                        .padding(.top, 4)
                    if let url = runtime.addressForSystemBrowser(tab) {
                        Button(Strings.Browser.openInExternal) { runtime.openExternal(url) }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color(uiColor: .pairxText))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .buttonStyle(.plain)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(uiColor: .appBackground))
    }
}

/// What stands before an address only when it matters: a private tab, a page that came unprotected.
struct BrowserConnectionMark: View {
    let tab: BrowserTab

    var body: some View {
        if tab.isPrivate {
            Image(systemName: "eye.slash")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color(uiColor: .pairxText))
                .accessibilityHidden(true)
        }
        if tab.isInsecure {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
        }
    }
}

/// The thin line of a loading page at the very top of it.
struct BrowserLoadingLine: View {
    let tab: BrowserTab?

    var body: some View {
        ZStack(alignment: .leading) {
            if let tab, tab.isLoading, tab.errorMessage == nil {
                Bar(progress: tab.progress)
                    // Another tab's line does not grow out of this one's.
                    .id(tab.id)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 2, maxHeight: 2, alignment: .leading)
        .animation(.easeOut(duration: 0.25), value: tab?.isLoading == true)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Bar: View {
        let progress: Double
        /// WebKit says nothing between asking a site and its first answer; the line creeps on meanwhile, so that a slow
        /// site does not look like a stopped one.
        @State private var crept = 0.04

        var body: some View {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .frame(width: proxy.size.width * crept)
                    Rectangle()
                        .frame(width: proxy.size.width * progress)
                        .animation(.easeOut(duration: 0.2), value: progress)
                }
                .foregroundStyle(Color(uiColor: .pairxAccentFill))
            }
            .onAppear { withAnimation(.easeOut(duration: 20)) { crept = 0.6 } }
        }
    }
}

/// The page of a minimized browser, kept in the window so that its sound and Picture in Picture go on.
struct BrowserBackgroundHost: View {
    @ObservedObject var runtime: BrowserRuntime

    var body: some View {
        if let tab = runtime.activeTab {
            BrowserWebHostView(runtime: runtime, tab: tab)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A short notice over the browser's screens.
struct BrowserToast: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color(uiColor: .pairxText))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .modifier(BrowserGlassCard(cornerRadius: 20))
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// The sheets and questions a page or a download brings up, the same over the full-screen browser and over its half of the
/// screen with a chat: one of the two is always the place where they appear.
struct BrowserPresentations: ViewModifier {
    @ObservedObject var runtime: BrowserRuntime
    @Environment(\.colorScheme) private var scheme
    @State private var pickedWatchChat: Conversation?

    private var activeTab: BrowserTab? { runtime.activeTab }

    func body(content: Content) -> some View {
        content
        // The room's strip goes away with it: the reason must not be left out.
        .onChange(of: runtime.watch.phase) { phase in
            if case .failed(let reason) = phase { runtime.showToast(reason) }
        }
        .sheet(item: $runtime.library) { section in
            BrowserLibrarySheet(
                runtime: runtime,
                section: section,
                openURL: { url in runtime.navigateActiveTab(to: url) },
                close: { runtime.library = nil }
            )
            .preferredColorScheme(scheme)
        }
        .sheet(isPresented: Binding(
            get: { runtime.showingDownloads },
            set: { runtime.showingDownloads = $0 }
        )) {
            BrowserDownloadsSheet(runtime: runtime) { runtime.showingDownloads = false }
                .preferredColorScheme(scheme)
        }
        .sheet(isPresented: Binding(
            get: { runtime.needsEngineChoice },
            set: { if !$0 { runtime.cancelEngineChoice() } }
        )) {
            BrowserEngineChoiceSheet(runtime: runtime)
                .preferredColorScheme(scheme)
        }
        .sheet(item: Binding(
            get: { runtime.composeShare },
            set: { if $0 == nil { runtime.composeShare = nil } }
        )) { share in
            BrowserSendWithCommentSheet(
                runtime: runtime,
                share: share,
                send: { comment in
                    runtime.composeShare = nil
                    runtime.sendComposeShare(share, comment: comment)
                },
                toDraft: { comment in
                    runtime.composeShare = nil
                    if let origin = share.origin {
                        runtime.insertIntoDraft(url: share.url, quote: share.quote, comment: comment, origin: origin)
                    }
                },
                pickOtherChat: { comment in
                    runtime.composeShare = nil
                    if let quote = share.quote,
                       let formatted = BrowserQuoteMessage.format(quote: quote, url: share.url, comment: comment) {
                        runtime.pendingQuote = formatted
                    } else {
                        runtime.pendingShareURL = share.url
                    }
                },
                close: { runtime.composeShare = nil }
            )
            .preferredColorScheme(scheme)
        }
        .sheet(item: Binding(
            get: { runtime.pendingShareURL.map { ShareURLItem(url: $0) } },
            set: { if $0 == nil { runtime.pendingShareURL = nil } }
        )) { item in
            browserChatPicker(text: item.url.absoluteString, entities: [], title: Strings.Browser.shareToChat) {
                runtime.pendingShareURL = nil
            }
        }
        .sheet(item: Binding(
            get: { runtime.pendingQuote.map { QuoteShareItem(formatted: $0) } },
            set: { if $0 == nil { runtime.pendingQuote = nil } }
        )) { item in
            browserChatPicker(text: item.formatted.text, entities: item.formatted.entities, title: Strings.Browser.sendQuote) {
                runtime.pendingQuote = nil
            }
        }
        .sheet(item: Binding(
            get: { runtime.pendingShareFile },
            set: { if $0 == nil { runtime.pendingShareFile = nil } }
        )) { item in
            browserFilePicker(item: item) { runtime.pendingShareFile = nil }
        }
        .sheet(item: Binding(
            get: { runtime.pendingShareImageData.map { ImageDataBox(data: $0) } },
            set: { if $0 == nil { runtime.pendingShareImageData = nil } }
        )) { box in
            browserPhotoPicker(jpegData: box.data) { runtime.pendingShareImageData = nil }
        }
        .sheet(isPresented: Binding(
            get: { runtime.showingWatchSheet },
            set: { runtime.showingWatchSheet = $0 }
        )) {
            BrowserWatchRoomSheet(runtime: runtime) { runtime.showingWatchSheet = false }
                .preferredColorScheme(scheme)
        }
        .sheet(isPresented: Binding(
            get: { runtime.showingWatchChatPicker },
            set: { runtime.showingWatchChatPicker = $0 }
        ), onDismiss: {
            // The next sheet comes up only when this one has gone.
            guard let chat = pickedWatchChat else { return }
            pickedWatchChat = nil
            runtime.openWatchStart(conversationID: chat.id, conversationTitle: chat.name)
        }) {
            if let session = ChatRuntime.shared.session {
                ForwardPicker(
                    session: session,
                    title: Strings.Browser.watchTogether,
                    allows: { session.store.canWatchTogether(in: $0) },
                    offersSaved: false,
                    pick: { target in
                        pickedWatchChat = target
                        runtime.showingWatchChatPicker = false
                    },
                    cancel: { runtime.showingWatchChatPicker = false }
                )
                .preferredColorScheme(scheme)
            }
        }
        .confirmationDialog(
            Strings.Browser.imageActionsTitle,
            isPresented: Binding(
                get: { runtime.activeImagePrompt != nil },
                set: { if !$0 { runtime.activeImagePrompt = nil } }
            ),
            titleVisibility: .visible,
            presenting: runtime.activeImagePrompt
        ) { webImage in
            Button(Strings.Browser.sendImageToChat) {
                runtime.activeImagePrompt = nil
                runtime.prepareWebImageForChat(webImage)
            }
            Button(Strings.Chat.saveToPhotos) {
                runtime.activeImagePrompt = nil
                runtime.saveWebImageToPhotos(webImage)
            }
            if runtime.canSaveToZeytFiles {
                Button(Strings.Browser.saveToFiles) {
                    runtime.activeImagePrompt = nil
                    runtime.saveWebImageToZeytFiles(webImage)
                }
            }
            Button(Strings.Browser.copyImage) {
                runtime.activeImagePrompt = nil
                runtime.copyWebImage(webImage)
            }
            if let imageURL = webImage.webURL {
                Button(Strings.Browser.openImageTab) {
                    runtime.activeImagePrompt = nil
                    runtime.open(url: imageURL, origin: activeTab?.origin, isPrivate: activeTab?.isPrivate == true)
                }
            }
            Button(Strings.Common.cancel, role: .cancel) {
                runtime.activeImagePrompt = nil
            }
        }
        .alert(
            Strings.Browser.externalSchemeTitle,
            isPresented: Binding(
                get: { runtime.externalSchemePrompt != nil },
                set: { if !$0 { runtime.externalSchemePrompt = nil } }
            ),
            presenting: runtime.externalSchemePrompt
        ) { url in
            Button(Strings.Common.open) {
                runtime.externalSchemePrompt = nil
                runtime.openExternal(url)
            }
            Button(Strings.Common.cancel, role: .cancel) {
                runtime.externalSchemePrompt = nil
            }
        } message: { url in
            Text(Strings.Browser.externalSchemeNote(url.scheme ?? url.absoluteString))
        }
    }

    @ViewBuilder
    private func browserChatPicker(text: String, entities: [TextEntity], title: String, dismiss: @escaping () -> Void) -> some View {
        if let session = ChatRuntime.shared.session {
            ForwardPicker(
                session: session,
                title: title,
                allows: { session.store.canSendBrowserMessage(to: $0) },
                offersSaved: true,
                pick: { target in
                    dismiss()
                    runtime.sendToChat(text: text, entities: entities, target: target)
                },
                cancel: dismiss
            )
            .preferredColorScheme(scheme)
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private func browserFilePicker(item: BrowserDownloadItem, dismiss: @escaping () -> Void) -> some View {
        if let session = ChatRuntime.shared.session {
            ForwardPicker(
                session: session,
                title: Strings.Browser.sendFileToChat,
                allows: { session.store.canSendBrowserMedia(to: $0) },
                offersSaved: true,
                pick: { target in
                    dismiss()
                    runtime.sendDownloadToChat(item, target: target)
                },
                cancel: dismiss
            )
            .preferredColorScheme(scheme)
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private func browserPhotoPicker(jpegData: Data, dismiss: @escaping () -> Void) -> some View {
        if let session = ChatRuntime.shared.session {
            ForwardPicker(
                session: session,
                title: Strings.Browser.sendImageToChat,
                allows: { session.store.canSendBrowserMedia(to: $0) },
                offersSaved: true,
                pick: { target in
                    dismiss()
                    runtime.sendPreparedImageToChat(jpegData, target: target)
                },
                cancel: dismiss
            )
            .preferredColorScheme(scheme)
        } else {
            EmptyView()
        }
    }
}

// MARK: - Full-Screen Tabs Overview (Safari iOS 26–27 Style)

private struct BrowserTabsOverview: View {
    @ObservedObject var runtime: BrowserRuntime
    @Environment(\.colorScheme) private var scheme
    let close: () -> Void

    @State private var showingPrivate: Bool = false
    @State private var showingSettings = false
    @State private var showingLibrary = false
    @State private var showingDownloads = false
    @State private var shareToChatURL: URL?

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    private var visibleTabs: [BrowserTab] { runtime.tabs(isPrivate: showingPrivate) }
    private var regularTabsCount: Int { runtime.tabs(isPrivate: false).count }

    var body: some View {
        ZStack {
            Color(uiColor: .appBackground).ignoresSafeArea()

            Group {
                if visibleTabs.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: showingPrivate ? "eye.slash" : "square.on.square")
                            .font(.largeTitle)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .accessibilityHidden(true)
                        Text(showingPrivate ? Strings.Browser.privateTabs : Strings.Browser.emptyTabs)
                            .font(.headline)
                            .foregroundStyle(Color(uiColor: .pairxText))
                        Text(showingPrivate ? Strings.Browser.privateNote : Strings.Browser.emptyTabsNote)
                            .font(.subheadline)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(pageSwitchDragGesture)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(visibleTabs) { tab in
                                BrowserTabCardView(
                                    tab: tab,
                                    isActive: runtime.activeTab?.id == tab.id,
                                    isWatchTab: runtime.watchTabID == tab.id && runtime.watch.phase.isActive,
                                    snapshot: runtime.snapshots[tab.id],
                                    favicon: runtime.favicon(for: tab),
                                    onSelect: {
                                        runtime.selectTab(tab.id)
                                        close()
                                    },
                                    onClose: {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                                            runtime.closeTab(tab.id)
                                        }
                                    },
                                    onCopyLink: { url in runtime.copyLink(url) },
                                    onShareToChat: { url in shareToChatURL = url },
                                    onBookmark: { url, title in
                                        guard let store = runtime.store, store.isBookmarked(url) || store.canBookmark(url) else { return }
                                        let added = runtime.store?.toggleBookmark(url: url, title: title) == true
                                        runtime.showToast(added ? Strings.Browser.bookmarked : Strings.Browser.bookmarkRemoved)
                                    },
                                    isBookmarked: { url in runtime.store?.isBookmarked(url) == true },
                                    onCloseOthers: {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                                            runtime.closeOtherTabs(keeping: tab.id)
                                        }
                                    },
                                    onReturnToOrigin: tab.origin.map { origin in
                                        {
                                            close()
                                            runtime.returnToOrigin(origin)
                                        }
                                    },
                                    hasOtherTabs: visibleTabs.count > 1
                                )
                                .transition(.scale(scale: 0.88).combined(with: .opacity))
                            }
                        }
                        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: visibleTabs.map(\.id))
                        .padding(.horizontal, 16)
                        .padding(.top, 68)
                        .padding(.bottom, 108)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .id(showingPrivate)
            .transition(
                .asymmetric(
                    insertion: .move(edge: showingPrivate ? .leading : .trailing).combined(with: .opacity),
                    removal: .move(edge: showingPrivate ? .trailing : .leading).combined(with: .opacity)
                )
            )

            // Floating top & bottom Liquid Glass chrome over the full-screen tabs grid.
            VStack(spacing: 0) {
                // Buttons of a fixed size over the tabs: their signs stop growing where the circles end.
                topBar.dynamicTypeSize(...DynamicTypeSize.xLarge)
                if let toast = runtime.toast { BrowserToast(message: toast).padding(.top, 8) }
                Spacer(minLength: 0)
                bottomBar.dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .animation(.easeInOut(duration: 0.2), value: runtime.toast)
        }
        .onAppear {
            showingPrivate = runtime.activeTab?.isPrivate == true
            runtime.showsPrivateTabs = showingPrivate
        }
        .onChange(of: showingPrivate) { runtime.showsPrivateTabs = $0 }
        .onDisappear { runtime.showsPrivateTabs = false }
        // Sheets open directly ON TOP of the Tabs Overview without dismissing it.
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                ScrollView {
                    BrowserSettingsPage(runtime: runtime)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, 32)
                }
                .background(Color(uiColor: .appBackground).ignoresSafeArea())
                .navigationTitle(Strings.Browser.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { showingSettings = false } label: {
                            Image(systemName: "xmark")
                        }
                        .tint(.primary)
                        .accessibilityLabel(Strings.Common.close)
                    }
                }
            }
            .pairxTint()
            .preferredColorScheme(scheme)
        }
        .sheet(isPresented: $showingLibrary) {
            BrowserLibrarySheet(
                runtime: runtime,
                openURL: { url in
                    showingLibrary = false
                    runtime.navigateActiveTab(to: url)
                    close()
                },
                close: { showingLibrary = false }
            )
            .preferredColorScheme(scheme)
        }
        .sheet(isPresented: $showingDownloads) {
            BrowserDownloadsSheet(runtime: runtime) { showingDownloads = false }
                .preferredColorScheme(scheme)
        }
        .sheet(item: Binding(
            get: { shareToChatURL.map { ShareURLItem(url: $0) } },
            set: { if $0 == nil { shareToChatURL = nil } }
        )) { item in
            if let session = ChatRuntime.shared.session {
                ForwardPicker(
                    session: session,
                    title: Strings.Browser.shareToChat,
                    allows: { session.store.canSendBrowserMessage(to: $0) },
                    offersSaved: true,
                    pick: { target in
                        shareToChatURL = nil
                        let clean = runtime.cleanURLForSharing(item.url)
                        runtime.sendToChat(text: clean.absoluteString, entities: [], target: target)
                    },
                    cancel: { shareToChatURL = nil }
                )
                .preferredColorScheme(scheme)
            }
        }
    }

    private var pageSwitchDragGesture: some Gesture {
        DragGesture(minimumDistance: 28)
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) * 1.4 else { return }
                if value.translation.width > 48 && !showingPrivate {
                    switchMode(toPrivate: true)
                } else if value.translation.width < -48 && showingPrivate {
                    switchMode(toPrivate: false)
                }
            }
    }

    private func switchMode(toPrivate: Bool) {
        guard showingPrivate != toPrivate else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            showingPrivate = toPrivate
        }
    }

    private var topBar: some View {
        BrowserGlassGroup(spacing: 10) {
            HStack {
                actionsMenuButton
                Spacer(minLength: 0)
                Button { showingSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .modifier(BrowserGlassCircle())
                .accessibilityLabel(Strings.Settings.title)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var actionsMenuButton: some View {
        Menu {
            Button { showingLibrary = true } label: {
                Label(Strings.Browser.library, systemImage: "book")
            }
            if !runtime.downloads.isEmpty {
                Button { showingDownloads = true } label: {
                    Label(Strings.Browser.downloads, systemImage: "arrow.down.circle")
                }
            }
            if !visibleTabs.isEmpty {
                Divider()
                Button(role: .destructive) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        runtime.closeTabs(isPrivate: showingPrivate)
                    }
                } label: {
                    Label(Strings.Browser.closeAllTabs, systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color(uiColor: .pairxText))
                .frame(width: 46, height: 46)
                .contentShape(Circle())
        }
        .modifier(BrowserGlassCircle())
        .accessibilityLabel(Strings.Chat.more)
    }

    private var bottomBar: some View {
        BrowserGlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                // Bottom-left: '+' new tab button (regular or private depending on active mode).
                Button {
                    runtime.openNewTab(isPrivate: showingPrivate)
                    close()
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.regular))
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .modifier(BrowserGlassCircle())
                .accessibilityLabel(showingPrivate ? Strings.Browser.newPrivateTab : Strings.Browser.newTab)

                // Bottom-center: private tabs or regular ones.
                BrowserTabsModeSwitch(
                    showingPrivate: showingPrivate,
                    regularTitle: regularTabsCount > 0 ? Strings.Browser.tabsCount(regularTabsCount) : Strings.Browser.regularTabs,
                    privateTitle: Strings.Browser.privateTabs,
                    onSwitch: { switchMode(toPrivate: $0) }
                )

                // Bottom-right: prominent Done button matching Safari's checkmark circle.
                Button {
                    if visibleTabs.isEmpty {
                        runtime.openNewTab(isPrivate: showingPrivate)
                    } else if runtime.activeTab?.isPrivate != showingPrivate, let target = visibleTabs.last {
                        runtime.selectTab(target.id)
                    }
                    close()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .pairxOnAccentFill))
                        .frame(width: 46, height: 46)
                        .background(Color(uiColor: .pairxAccentFill), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Strings.Common.done)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }
}

/// Private tabs on the left, regular ones on the right, both names whole; the pill slides under the chosen one. A tap or
/// a swipe along it switches.
private struct BrowserTabsModeSwitch: View {
    let showingPrivate: Bool
    let regularTitle: String
    let privateTitle: String
    let onSwitch: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            segment(privateTitle, selected: showingPrivate) { onSwitch(true) }
            segment(regularTitle, selected: !showingPrivate) { onSwitch(false) }
        }
        .background {
            GeometryReader { proxy in
                Capsule()
                    .fill(Color(uiColor: .pairxText).opacity(scheme == .dark ? 0.16 : 0.09))
                    .frame(width: max(proxy.size.width / 2 - 8, 0), height: 36)
                    .position(x: proxy.size.width * (showingPrivate ? 0.25 : 0.75), y: proxy.size.height / 2)
            }
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 46)
        .contentShape(Capsule())
        .simultaneousGesture(
            DragGesture(minimumDistance: 16).onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                onSwitch(value.translation.width < 0)
            }
        )
        .modifier(BrowserGlassCapsule())
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(Color(uiColor: selected ? .pairxText : .pairxMuted))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Portrait Safari-style tab card with strict 0.72 aspect framing, dark translucent close badge,
/// favicon + title below, swipe-to-close gesture, and context menu.
private struct BrowserTabCardView: View {
    let tab: BrowserTab
    let isActive: Bool
    let isWatchTab: Bool
    let snapshot: UIImage?
    let favicon: UIImage?
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCopyLink: (URL) -> Void
    let onShareToChat: (URL) -> Void
    let onBookmark: (URL, String) -> Void
    let isBookmarked: (URL) -> Bool
    let onCloseOthers: () -> Void
    let onReturnToOrigin: (() -> Void)?
    let hasOtherTabs: Bool

    @Environment(\.colorScheme) private var scheme
    @State private var dragX: CGFloat = 0
    @State private var isSwipingHorizontally = false

    private let dismissThreshold: CGFloat = 84
    private let cardCornerRadius: CGFloat = 22

    var body: some View {
        VStack(spacing: 8) {
            // Base Color defines exact 0.72 portrait grid geometry; snapshot sits inside overlay so it can never overflow its column.
            Color(uiColor: .pairxSurface)
                .aspectRatio(0.72, contentMode: .fit)
                .overlay(alignment: .top) {
                    if let snapshot {
                        Image(uiImage: snapshot)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        placeholderPreview
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if isWatchTab {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(.green)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            Text(Strings.Browser.watchActiveTabBadge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
                        .padding(.leading, 8)
                        .padding(.bottom, 8)
                        .padding(.trailing, 8)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Color.black.opacity(0.55), in: Circle())
                            .frame(width: 44, height: 44, alignment: .topTrailing)
                            .padding(.top, 8)
                            .padding(.trailing, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .accessibilityLabel(Strings.Browser.closeTab)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                        .stroke(
                            isWatchTab
                                ? Color(uiColor: .pairxAccentFill)
                                : (isActive ? Color(uiColor: .pairxAccentFill).opacity(0.8) : Color(uiColor: .separator).opacity(0.28)),
                            lineWidth: isWatchTab ? 2.2 : (isActive ? 1.5 : 0.5)
                        )
                }
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.35 : 0.10), radius: 10, y: 4)

            // Safari-style centered favicon badge + single-line title cleanly below the card.
            HStack(spacing: 6) {
                tabBadge
                Text(tab.displayTitle)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .offset(x: dragX)
        .rotationEffect(.degrees(Double(dragX) / 28.0))
        .opacity(max(0.25, 1.0 - Double(abs(dragX)) / 220.0))
        .contentShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
        .onTapGesture {
            if abs(dragX) < 4 { onSelect() }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 16)
                .onChanged { value in
                    if !isSwipingHorizontally {
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.35 else { return }
                        isSwipingHorizontally = true
                    }
                    dragX = value.translation.width
                }
                .onEnded { value in
                    defer { isSwipingHorizontally = false }
                    guard isSwipingHorizontally else { return }
                    let predicted = value.predictedEndTranslation.width
                    if abs(dragX) > dismissThreshold || abs(predicted) > 180 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let direction: CGFloat = dragX >= 0 ? 320 : -320
                        withAnimation(.easeOut(duration: 0.18)) { dragX = direction }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { onClose() }
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragX = 0 }
                    }
                }
        )
        .contextMenu {
            if let url = tab.url {
                Button { onShareToChat(url) } label: {
                    Label(Strings.Browser.shareToChat, systemImage: "paperplane")
                }
                Button { onCopyLink(url) } label: {
                    Label(Strings.Browser.copyLink, systemImage: "doc.on.doc")
                }
                Button { onBookmark(url, tab.displayTitle) } label: {
                    Label(
                        isBookmarked(url) ? Strings.Browser.removeBookmark : Strings.Browser.addBookmark,
                        systemImage: isBookmarked(url) ? "bookmark.slash" : "bookmark"
                    )
                }
                Divider()
            }
            if let origin = tab.origin, let onReturnToOrigin {
                Button { onReturnToOrigin() } label: {
                    Label(
                        origin.messageID != nil ? Strings.Browser.goToMessage(origin.conversationName) : Strings.Browser.returnToChat(origin.conversationName),
                        systemImage: "bubble.left"
                    )
                }
                Divider()
            }
            Button(role: .destructive) { onClose() } label: {
                Label(Strings.Browser.closeTab, systemImage: "xmark")
            }
            if hasOtherTabs {
                Button(role: .destructive) { onCloseOthers() } label: {
                    Label(Strings.Browser.closeOtherTabs, systemImage: "trash")
                }
            }
        }
        // One element for VoiceOver: the card opens the tab, closing it is its action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.displayTitle)
        .accessibilityValue(isWatchTab ? Strings.Browser.watchActiveTabBadge : (tab.displayHost == tab.displayTitle ? "" : tab.displayHost))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
        .accessibilityAction(named: Strings.Browser.closeTab) { onClose() }
    }

    private var placeholderPreview: some View {
        ZStack {
            Color(uiColor: .pairxSurface)
            VStack(spacing: 8) {
                Group {
                    if tab.isPrivate {
                        Image(systemName: "eye.slash")
                            .font(.title2)
                    } else {
                        PairxGlyph.image("pairx.browser", size: 30)
                    }
                }
                .foregroundStyle(Color(uiColor: .pairxMuted))
                if !tab.displayHost.isEmpty {
                    Text(tab.displayHost)
                        .font(.caption)
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    @ViewBuilder
    private var tabBadge: some View {
        let host = tab.displayHost
        if let favicon {
            BrowserSiteIconView(
                icon: favicon,
                title: tab.displayTitle,
                host: host,
                size: 18,
                cornerRadius: 9,
                font: .caption2.weight(.bold)
            )
        } else if tab.isPrivate {
            Image(systemName: "eye.slash.fill")
                .font(.caption2)
                .foregroundStyle(Color(uiColor: .pairxMuted))
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
        } else if !host.isEmpty {
            BrowserSiteIconView(
                icon: nil,
                title: tab.displayTitle,
                host: host,
                size: 18,
                cornerRadius: 9,
                font: .caption2.weight(.bold)
            )
        } else {
            PairxGlyph.image("pairx.browser", size: 15)
                .foregroundStyle(Color(uiColor: .pairxMuted))
                .accessibilityHidden(true)
        }
    }
}

// MARK: - One-time Search Engine Picker

struct BrowserEngineChoiceSheet: View {
    @ObservedObject var runtime: BrowserRuntime

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(Strings.Browser.chooseEngineNote)
                        .font(.subheadline)
                        .foregroundStyle(Color(uiColor: .pairxMuted))

                    ProfileGroup {
                        ForEach(Array(BrowserSearchEngine.allCases.enumerated()), id: \.element.id) { index, engine in
                            if index > 0 { ProfileDivider() }
                            Button {
                                runtime.chooseEngine(engine)
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: engine == .duckDuckGo ? "shield.lefthalf.filled" : "magnifyingglass")
                                        .font(.title3)
                                        .foregroundStyle(Color(uiColor: .pairxAccent))
                                        .frame(width: 30)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(engine.title)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(Color(uiColor: .pairxText))
                                        Text(engine.subtitle)
                                            .font(.footnote)
                                            .foregroundStyle(Color(uiColor: .pairxMuted))
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(Color(uiColor: .pairxMuted))
                                        .accessibilityHidden(true)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .frame(minHeight: 56)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .background(Color(uiColor: .appBackground).ignoresSafeArea())
            .navigationTitle(Strings.Browser.chooseEngineTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        runtime.cancelEngineChoice()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .tint(.primary)
                    .accessibilityLabel(Strings.Common.close)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Liquid Glass Surfaces

struct BrowserGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

struct BrowserGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.1), radius: 8, y: 3)
        }
    }
}

private struct BrowserGlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.1), radius: 8, y: 3)
        }
    }
}

struct BrowserGlassCard: ViewModifier {
    var cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.12), radius: 12, y: 4)
        }
    }
}

// Known by what they hold. They are made anew on every redraw (a loading page brings dozens), and with a random id
// SwiftUI would take each one for another item and close and open the sheet again.
private struct ShareURLItem: Identifiable {
    var id: URL { url }
    let url: URL
}

private struct QuoteShareItem: Identifiable {
    var id: String { formatted.text }
    let formatted: BrowserQuoteMessage.Formatted
}

private struct ImageDataBox: Identifiable {
    var id: Int { data.count }
    let data: Data
}

private struct BrowserActivitySheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Compact send-with-comment sheet for replying to the originating chat/message or putting a link/quote into draft.
private struct BrowserSendWithCommentSheet: View {
    @ObservedObject var runtime: BrowserRuntime
    let share: BrowserComposeShare
    let send: (String) -> Void
    let toDraft: (String) -> Void
    let pickOtherChat: (String) -> Void
    let close: () -> Void

    @State private var comment = ""
    @FocusState private var commentFocused: Bool

    private var host: String { BrowserAddress.displayHost(for: share.url) }
    private var headerTitle: String {
        if let origin = share.origin {
            return origin.messageID != nil
                ? Strings.Browser.replyInChat(origin.conversationName)
                : Strings.Browser.sendToOrigin(origin.conversationName)
        }
        return Strings.Browser.shareToChat
    }

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let origin = share.origin, origin.messageID != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "arrowshape.turn.up.left.fill")
                            .font(.caption2)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .accessibilityHidden(true)
                        Text(Strings.Browser.replyContextNote(origin.conversationName))
                            .font(.caption)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                }

                // Preview card: quote blockquote or site favicon + title + clean host.
                VStack(alignment: .leading, spacing: 8) {
                    if let quote = share.quote, !quote.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color(uiColor: .pairxAccentFill))
                                .frame(width: 3)
                            Text(quote)
                                .font(.footnote)
                                .foregroundStyle(Color(uiColor: .pairxText))
                                .lineLimit(4)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        BrowserSiteIconView(
                            icon: runtime.favicon(forHost: host),
                            title: share.title,
                            host: host,
                            size: 32,
                            cornerRadius: 8,
                            font: .footnote.weight(.semibold)
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(share.title.isEmpty ? host : share.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color(uiColor: .pairxText))
                                .lineLimit(1)
                            Text(host.isEmpty ? share.url.absoluteString : host)
                                .font(.caption)
                                .foregroundStyle(Color(uiColor: .pairxMuted))
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Optional comment input field.
                TextField(Strings.Browser.commentPlaceholder, text: $comment, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...4)
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .focused($commentFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // Action row: To Draft (secondary) + Send (primary).
                HStack(spacing: 10) {
                    if share.origin != nil {
                        Button {
                            toDraft(comment)
                        } label: {
                            Label(Strings.Browser.putInDraft, systemImage: "text.insert")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .pairxText))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color(uiColor: .pairxSurface), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        send(comment)
                    } label: {
                        Label(Strings.Chat.send, systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .pairxOnAccentFill))
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Color(uiColor: .pairxAccentFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .appBackground).ignoresSafeArea())
            .navigationTitle(headerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                    }
                    .tint(.primary)
                    .accessibilityLabel(Strings.Common.close)
                }
                if share.origin != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(Strings.Browser.shareToChat) {
                            pickOtherChat(comment)
                        }
                        .font(.subheadline)
                        .tint(.primary)
                    }
                }
            }
        }
        .pairxTint()
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Non-WebView Two-Finger Swipe-Down Minimize Gesture

/// Attaches a lightweight non-blocking 2-finger downward `UIPanGestureRecognizer` onto the browser sheet's
/// UIKit host container so 2-finger swipe-down minimize works identically on Start Page and Error Page
/// without double-firing on loaded `WKWebView` tabs (which own their pinch-aware recognizer).
private struct BrowserTwoFingerMinimizeInstaller: UIViewRepresentable {
    let isEnabled: Bool
    let onProgress: (CGFloat) -> Void
    let onCommit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onProgress: onProgress, onCommit: onCommit)
    }

    func makeUIView(context: Context) -> HostProbeView {
        let view = HostProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onAttach = { [weak coordinator = context.coordinator] host in
            guard let coordinator else { return }
            coordinator.attach(to: host, enabled: coordinator.latestEnabled)
        }
        return view
    }

    func updateUIView(_ uiView: HostProbeView, context: Context) {
        context.coordinator.latestEnabled = isEnabled
        context.coordinator.onProgress = onProgress
        context.coordinator.onCommit = onCommit
        if let host = uiView.superview {
            context.coordinator.attach(to: host, enabled: isEnabled)
        }
    }

    static func dismantleUIView(_ uiView: HostProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class HostProbeView: UIView {
        var onAttach: ((UIView) -> Void)?

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            if let superview {
                onAttach?(superview)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var latestEnabled: Bool
        var onProgress: (CGFloat) -> Void
        var onCommit: () -> Void

        private weak var attachedView: UIView?
        private var pan: UIPanGestureRecognizer?
        private var engaged = false
        private var thresholdHapticFired = false

        private static let engageDeadZone: CGFloat = 12
        private static let commitDistance: CGFloat = 90
        private static let commitVelocity: CGFloat = 500

        init(isEnabled: Bool, onProgress: @escaping (CGFloat) -> Void, onCommit: @escaping () -> Void) {
            self.latestEnabled = isEnabled
            self.onProgress = onProgress
            self.onCommit = onCommit
        }

        func attach(to view: UIView, enabled: Bool) {
            if attachedView !== view {
                detach()
                let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
                recognizer.minimumNumberOfTouches = 2
                recognizer.maximumNumberOfTouches = 2
                recognizer.cancelsTouchesInView = false
                recognizer.delaysTouchesBegan = false
                recognizer.delaysTouchesEnded = false
                recognizer.delegate = self
                view.addGestureRecognizer(recognizer)
                attachedView = view
                pan = recognizer
            }
            if pan?.isEnabled != enabled {
                if !enabled && engaged {
                    engaged = false
                    thresholdHapticFired = false
                    onProgress(0)
                }
                pan?.isEnabled = enabled
            }
        }

        func detach() {
            if engaged {
                engaged = false
                thresholdHapticFired = false
                onProgress(0)
            }
            if let pan, let attachedView {
                attachedView.removeGestureRecognizer(pan)
            }
            pan = nil
            attachedView = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                engaged = false
                thresholdHapticFired = false

            case .changed:
                let translation = gesture.translation(in: attachedView)
                if !engaged {
                    guard translation.y > Self.engageDeadZone,
                          translation.y > abs(translation.x) * 1.5
                    else { return }
                    engaged = true
                }
                let effectiveY = max(0, translation.y - Self.engageDeadZone)
                let span = max(1, Self.commitDistance - Self.engageDeadZone)
                let progress = min(max(effectiveY / span, 0), 1)
                onProgress(progress)

                if translation.y >= Self.commitDistance, !thresholdHapticFired {
                    thresholdHapticFired = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } else if translation.y < Self.commitDistance * 0.7 {
                    thresholdHapticFired = false
                }

            case .ended:
                let translation = gesture.translation(in: attachedView)
                let velocity = gesture.velocity(in: attachedView)
                let shouldCommit = engaged && (
                    translation.y >= Self.commitDistance ||
                    (translation.y > 24 && velocity.y > Self.commitVelocity)
                )
                engaged = false
                thresholdHapticFired = false
                onProgress(0)
                if shouldCommit {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onCommit()
                }

            case .cancelled, .failed:
                if engaged {
                    engaged = false
                    thresholdHapticFired = false
                    onProgress(0)
                }

            default:
                break
            }
        }
    }
}
