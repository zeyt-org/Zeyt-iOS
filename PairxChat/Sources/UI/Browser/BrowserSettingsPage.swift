import SwiftUI

/// Profile → Settings → Browser: toggle in-app links, choose DuckDuckGo or Google, clear browsing data.
struct BrowserSettingsPage: View {
    @ObservedObject var runtime = BrowserRuntime.shared
    @State private var confirmClear = false
    @State private var clearedNotice = false

    private var accent: Color { Color(uiColor: .pairxAccent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProfileGroup(footer: Strings.Browser.settingsInAppNote) {
                ProfileCell {
                    PairxGlyph.image("pairx.browser", size: 19)
                        .foregroundStyle(accent)
                        .frame(width: 30)
                        .padding(.trailing, 2)
                        .accessibilityHidden(true)
                    Toggle(
                        Strings.Browser.settingsInApp,
                        isOn: Binding(
                            get: { runtime.openLinksInApp },
                            set: { runtime.openLinksInApp = $0 }
                        )
                    )
                }
            }

            ProfileGroup(footer: Strings.Browser.protectionNote) {
                ProfileCell {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.body)
                        .foregroundStyle(accent)
                        .frame(width: 30)
                        .padding(.trailing, 2)
                        .accessibilityHidden(true)
                    Toggle(
                        Strings.Browser.protectionTitle,
                        isOn: Binding(
                            get: { runtime.trackingProtectionEnabled },
                            set: { runtime.trackingProtectionEnabled = $0 }
                        )
                    )
                }
                if !runtime.protectionDisabledHosts.isEmpty {
                    ProfileDivider()
                    ProfileRow(
                        icon: "arrow.counterclockwise",
                        tint: accent,
                        title: Strings.Browser.protectionResetExceptions(runtime.protectionDisabledHosts.count),
                        chevron: false,
                        plain: true
                    ) {
                        runtime.clearProtectionExceptions()
                    }
                }
            }

            ProfileGroup(Strings.Browser.settingsEngine) {
                ForEach(Array(BrowserSearchEngine.allCases.enumerated()), id: \.element.id) { index, engine in
                    if index > 0 { ProfileDivider() }
                    Button {
                        runtime.searchEngine = engine
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: engine == .duckDuckGo ? "shield.lefthalf.filled" : "magnifyingglass")
                                .font(.system(size: 19))
                                .foregroundStyle(accent)
                                .frame(width: 30)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(engine.title)
                                    .font(.body)
                                    .foregroundStyle(Color(uiColor: .pairxText))
                                Text(engine.subtitle)
                                    .font(.footnote)
                                    .foregroundStyle(Color(uiColor: .pairxMuted))
                            }
                            Spacer(minLength: 0)
                            if runtime.searchEngine == engine {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(runtime.searchEngine == engine ? .isSelected : [])
                }
            }

            ProfileGroup(footer: clearedNotice ? Strings.Browser.settingsCleared : "") {
                ProfileRow(
                    icon: "trash",
                    tint: .red,
                    title: Strings.Browser.settingsClearData,
                    chevron: false,
                    destructive: true,
                    plain: true
                ) {
                    confirmClear = true
                }
            }
        }
        .confirmationDialog(Strings.Browser.settingsClearData, isPresented: $confirmClear, titleVisibility: .visible) {
            Button(Strings.Browser.settingsClearData, role: .destructive) {
                Task {
                    await runtime.clearWebsiteData()
                    clearedNotice = true
                }
            }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: {
            Text(Strings.Browser.settingsClearConfirm)
        }
    }

    static var settingsRowValue: String {
        let runtime = BrowserRuntime.shared
        guard runtime.openLinksInApp else { return Strings.Settings.off }
        return runtime.searchEngine?.title ?? Strings.Browser.settingsEngineNotSet
    }
}
