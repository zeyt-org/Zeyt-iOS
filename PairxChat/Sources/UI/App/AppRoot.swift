import SafariServices
import SwiftUI

extension View {
    /// System buttons at the large size: the app's glass button (`glassButton`, UI/PairxGlass+Media.swift), so the
    /// two stay one style.
    func appButton(prominent: Bool = false) -> some View {
        glassButton(prominent: prominent).controlSize(.large)
    }
}

/// The whole app: launch, sign-in and the tabs.
struct AppRoot: View {
    /// The app's one session: a call's VoIP push may have signed in through it before this screen was drawn (CallCenter.wake).
    @StateObject private var session = AppSession.shared
    @ObservedObject private var lock = AppLock.shared
    /// The account whose mini-apps are installed (AppsRuntime), until its shell leaves for good.
    @State private var appsAccount: String?
    /// The account the passcode belongs to (AppLock): signing out of it, or another account signing in, turns it off.
    @State private var lockAccount: String?
    /// The language the app speaks (AppLanguage): a choice inside the app draws every screen anew in it, at once.
    @State private var language = AppLanguage.code
    #if DEBUG
    /// `-demoDocument`: the editor of Zeyt Docs on the demonstration's document, until «Файлы» open it.
    @State private var demoDocument = ProcessInfo.processInfo.arguments.contains("-demoDocument") || DocDebugEntry.ask != nil
    #endif
    /// Before the first frame: whether the app opens locked, then the kept account's chats (AppSession.open).
    init() {
        AppLock.shared.prepare()
        AppSession.shared.open()
    }
    /// What dissolves into what: the tabs, and the welcome into sign-in and back. The launch and the welcome are one
    /// screen (AppLoading); sign-in slides through its own steps (AppEmailAuth).
    private var stage: String {
        switch session.phase {
        case .shell(let user, _): return user.id
        case .email: return "email"
        case .asking: return "asking"
        case .loading, .welcome: return ""
        }
    }
    /// Loading and the welcome are one screen (AppLoading): kept as one view, so the wave does not start again.
    private var launching: Bool {
        switch session.phase {
        case .loading, .welcome: return true
        default: return false
        }
    }
    private var welcoming: Bool { if case .welcome = session.phase { return true } else { return false } }
    var body: some View {
        Group {
            Group {
                if launching {
                    AppLoading(waiting: !welcoming, controls: welcoming ? AnyView(AppWelcome(session: session)) : nil).transition(.opacity)
                } else {
                switch session.phase {
                case .loading, .welcome: EmptyView()
                case .email(let screen): AppEmailAuth(session: session, screen: screen).transition(.opacity)
                case .asking(_, let sure): AppEarlierKeys(session: session, sure: sure).transition(.opacity)
                case .shell(let user, let preview):
                    AppShell(session: session, user: user, preview: preview).id(user.id).transition(.opacity)
                        .onAppear {
                            AppsRuntime.shared.install(client: preview ? nil : session.client, account: user.id, name: user.fullName, preview: preview)
                            appsAccount = user.id
                            if !preview { lockAccount = user.id }
                        }
                }
                }
            }
            // Every screen is drawn anew in the language chosen; the session and the account stay as they are.
            .id(language)
        }
        .onReceive(NotificationCenter.default.publisher(for: AppLanguage.didChange)) { _ in language = AppLanguage.code }
        // Apps belong to the signed-in account and go with it when the phase leaves its
        // shell (sign-out, another account). Not on `onDisappear`, which also fires while a full-screen cover (friends)
        // hides the shell, and not on a view's removal: inside this switch that came right after the install, so the
        // apps were gone before the shell was used («Приложения недоступны»).
        .onChange(of: stage) { next in
            // The passcode belongs to the person signed in: leaving the shell (sign-out, a deleted
            // account, another account) turns it off. A cold start offline opens the kept chats, or stays on the welcome
            // screen without a shell; both keep it.
            if let account = lockAccount, next != account { AppLock.shared.turnOff(); lockAccount = nil }
            guard let account = appsAccount, next != account else { return }
            AppsRuntime.shared.uninstall(account: account)
            appsAccount = nil
        }
        .animation(.easeInOut(duration: 0.35), value: stage)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(uiColor: .appBackground).ignoresSafeArea())
        // Until the lock's own window is up nothing of the app is seen, not for a frame.
        .overlay { if lock.uncovered { Color(uiColor: .appBackground).ignoresSafeArea() } }
            // Only the tint here: a foreground style on the root would override every button's own colour below it
            // (destructive red, the accent of action rows) in the screens and in the sheets they present.
            .pairxTint()
            .preferredColorScheme(session.scheme).environment(\.locale, AppLanguage.locale)
            .task { await session.restore() }
            #if DEBUG
            .fullScreenCover(isPresented: $demoDocument) {
                if let ask = DocDebugEntry.ask { DocDebugCover(ask: ask) } else { DocDemoCover() }
            }
            #endif
            .onAppear {
                AppLock.shared.start()
                // «Забыли код-пароль?»: signing out opens the app without it; with nobody signed in, it just goes.
                AppLock.shared.signOut = { [session] in
                    // Not past the passcode to the question about the earlier keys: signed out of the account that waits.
                    if case .asking = session.phase {
                        Task {
                            await session.keepEarlierKeys()
                            if case .asking = session.phase { AppLock.shared.notice = session.notice } else { AppLock.shared.turnOff() }
                        }
                        return
                    }
                    guard case .shell(_, let preview) = session.phase, !preview else { AppLock.shared.turnOff(); return }
                    Task {
                        await session.logout()
                        if !session.notice.isEmpty { AppLock.shared.notice = session.notice }
                    }
                }
            }
    }
}
/// The welcome's bottom on the launch screen (AppLoading): create an account or sign in, or why that cannot be yet.
private struct AppWelcome: View {
    @ObservedObject var session: AppSession
    var body: some View {
        VStack(spacing: 12) {
            if !session.notice.isEmpty {
                Text(session.notice).font(.subheadline).multilineTextAlignment(.center)
                Button { Task { await session.restore() } } label: {
                    Group { if session.restoring { ProgressView() } else { Text(Strings.Common.retry) } }.frame(maxWidth: .infinity).frame(minHeight: 30)
                }.appButton().disabled(session.restoring)
            } else if session.client != nil {
                HStack(spacing: 12) {
                    Button { session.openEmail(.signUp) } label: {
                        Text(Strings.Welcome.createAccount).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).frame(minHeight: 30)
                    }.appButton(prominent: true)
                    Button { session.openEmail(.signIn) } label: {
                        Text(Strings.Welcome.signIn).font(.body.weight(.semibold)).frame(maxWidth: .infinity).frame(minHeight: 30)
                    }.appButton()
                }
                // A phone of the account scans this device's QR: the account and the protected chats open at once.
                AuthSecondaryButton(title: Strings.Welcome.otherDevice) { session.openQRSignIn() }
            } else { Text(Strings.Welcome.comingSoon).foregroundStyle(Color(uiColor: .pairxMuted)) }
            #if DEBUG
            AuthLink(title: Strings.Welcome.demo) { session.enterDemo() }.padding(.top, 8)
            #endif
        }.padding(.horizontal, 24).padding(.bottom, 12)
            // Larger, the buttons would cut their words in the pair and climb over the wave.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
/// Another account's keys of protected chats are still on this phone (AppSession.enter): asked before they go. A step like
/// those of sign-in, with no way past it but its two buttons.
private struct AppEarlierKeys: View {
    @ObservedObject var session: AppSession
    let sure: Bool
    var body: some View {
        AuthStep(title: Strings.AccountSwitch.title, subtitle: sure ? Strings.AccountSwitch.note : Strings.AccountSwitch.unreadableNote, busy: session.busy) {
            Text(Strings.AccountSwitch.cancelNote).font(.body).foregroundStyle(Color(uiColor: .pairxMuted)).fixedSize(horizontal: false, vertical: true)
            AuthNotice(text: session.notice)
        } actions: {
            AuthPrimaryButton(title: Strings.AccountSwitch.continue, busy: session.busy, destructive: true) { session.eraseEarlierKeys() }
            AuthSecondaryButton(title: Strings.AccountSwitch.cancel) { Task { await session.keepEarlierKeys() } }.disabled(session.busy)
        }
    }
}
/// Calls `end` once SwiftUI has taken the view out of the tree for good (the shell's `Removal`, for the root).
struct LegalChoice: Identifiable { let id: String }
/// A legal document (`terms`, `privacy`): it opens on zeyt.org in the in-app Safari, in the app's language, so the current
/// edition is always shown (without a network there is no sign-up anyway).
struct AppLegal: View {
    /// zeyt.org's page of a document: English at the root, Russian under /ru (zeyt-site/src/i18n).
    static func web(_ kind: String) -> URL? {
        guard kind == "terms" || kind == "privacy" else { return nil }
        let lang = AppLanguage.code == "ru" ? "/ru" : ""
        return URL(string: "https://\(Brand.site)\(lang)/\(kind)")
    }
    let kind: String
    var body: some View {
        if let url = Self.web(kind) { LegalWebPage(url: url).ignoresSafeArea() } else { Text(Strings.Legal.unavailable).padding(24) }
    }
}

/// The in-app Safari: the site as it is, with its own «Done»; no data of the app reaches the page.
private struct LegalWebPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let page = SFSafariViewController(url: url)
        page.preferredControlTintColor = .pairxAccent
        page.dismissButtonStyle = .done
        return page
    }
    func updateUIViewController(_ page: SFSafariViewController, context: Context) {}
}
