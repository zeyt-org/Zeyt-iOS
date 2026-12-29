import Combine
import SwiftUI
import UIKit

/// The sheet before a Watch Together room: what it is, what to watch, and the button that starts it. It only asks: the
/// room, its tab and the invite are `BrowserRuntime`'s, and begin after the sheet has closed on the person's tap.
@MainActor
final class WatchStartModel: ObservableObject {
    let conversationTitle: String
    let isGroup: Bool
    /// The other chat whose room the person would leave by starting or joining here.
    var leavesChat = ""
    let current: WatchStartPage?
    let recent: [WatchStartPage]

    @Published private(set) var stage: WatchStartStage = .asking
    /// The button was tapped, and the server is asked once more: minutes may have passed since the sheet opened.
    @Published private(set) var working = false
    @Published private(set) var problem: String?
    @Published private(set) var picked: WatchStartPage?
    @Published var text = "" {
        didSet {
            guard text != oldValue else { return }
            if !text.isEmpty { picked = nil }
            problem = nil
        }
    }
    @Published var choosingEngine = false

    private let ask: () async -> WatchRoomAnswer
    private let runtime: BrowserRuntime
    private var task: Task<Void, Never>?
    private var finished = false
    /// Said once, by the tap on the button: a page to start with, or `nil` to join the running room.
    var onConfirm: ((WatchStartPage?) -> Void)?
    /// The sheet was closed without that tap.
    var onCancel: (() -> Void)?

    init(runtime: BrowserRuntime, conversationTitle: String, isGroup: Bool, ask: @escaping () async -> WatchRoomAnswer) {
        self.runtime = runtime
        self.conversationTitle = conversationTitle
        self.isGroup = isGroup
        self.ask = ask
        current = WatchStart.current(runtime.activeTab)
        recent = WatchStart.recent(runtime.history, without: current)
        load()
    }

    var note: String { isGroup || conversationTitle.isEmpty ? Strings.Browser.watchStartNoteGroup : Strings.Browser.watchStartNote(conversationTitle) }

    var choice: WatchStartChoice {
        let choice = WatchStartChoice.of(text: text, picked: picked, engine: runtime.searchEngine)
        // A link into the app itself opens a screen here, not a page for the others.
        if case .page(let page) = choice, AppLinks.shows(page.url) { return .unsupported }
        return choice
    }

    func icon(for page: WatchStartPage) -> UIImage? { runtime.favicon(forHost: BrowserAddress.displayHost(for: page.url)) }

    func load() {
        stage = .asking
        run { model, answer in model.stage = .after(answer) }
    }

    func pick(_ page: WatchStartPage) {
        guard !working else { return }
        text = ""
        problem = nil
        picked = page
    }

    func choose(_ engine: BrowserSearchEngine) {
        runtime.searchEngine = engine
        start()
    }

    func start() {
        guard !working, !finished, stage == .start else { return }
        let page: WatchStartPage
        switch choice {
        case .page(let chosen): page = chosen
        case .searchWithoutEngine:
            choosingEngine = true
            return
        case .nothing, .unsupported: return
        }
        working = true
        run { model, answer in
            switch WatchStartStage.after(answer) {
            case .start: model.confirm(page)
            // Somebody was faster: the chosen page stays here, unshared.
            case .running: model.stage = .running
            case .asking, .unreachable: model.say(Strings.Browser.watchErrorUnavailable)
            }
        }
    }

    func join() {
        guard !working, !finished, stage == .running else { return }
        working = true
        run { model, answer in
            // Unknown joins as well: without a page there is nothing to share by mistake.
            guard case .none = answer else { return model.confirm(nil) }
            model.stage = .start
            model.say(Strings.Browser.watchRoomEnded)
        }
    }

    /// The sheet is gone, whichever way: an answer still on its way starts nothing.
    func close() {
        finished = true
        task?.cancel()
        onConfirm = nil
        onCancel?()
        onCancel = nil
    }

    private func run(_ then: @escaping (WatchStartModel, WatchRoomAnswer) -> Void) {
        task?.cancel()
        problem = nil
        task = Task { [weak self, ask] in
            let answer = await ask()
            guard let self, !Task.isCancelled, !self.finished else { return }
            self.working = false
            then(self, answer)
        }
    }

    private func confirm(_ page: WatchStartPage?) {
        finished = true
        // The button stays busy while the sheet slides away.
        working = true
        onCancel = nil
        onConfirm?(page)
        onConfirm = nil
    }

    private func say(_ text: String) {
        problem = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

/// Presented by UIKit from whatever is on top: the chat has no SwiftUI view of the browser to hang the sheet on.
@MainActor
final class WatchStartController: UIHostingController<AnyView> {
    let model: WatchStartModel
    private var subscriptions: Set<AnyCancellable> = []

    init(model: WatchStartModel, favicons: BrowserFaviconStore) {
        self.model = model
        super.init(rootView: AnyView(EmptyView()))
        rootView = AnyView(
            WatchStartSheet(model: model, favicons: favicons) { [weak self] in self?.dismiss(animated: true) }
                .pairxTint()
                .environment(\.locale, AppLanguage.locale)
        )
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.detents = [.medium(), .large()]
        sheetPresentationController?.prefersGrabberVisible = true
        // The theme may change while the sheet is open, by the clock too.
        AppSession.shared.$theme
            .sink { [weak self] theme in self?.overrideUserInterfaceStyle = theme == "dark" ? .dark : theme == "light" ? .light : .unspecified }
            .store(in: &subscriptions)
        // While the tap is being answered a swipe does not half-close the sheet; ✕ still cancels.
        model.$working.sink { [weak self] in self?.isModalInPresentation = $0 }.store(in: &subscriptions)
    }

    @available(*, unavailable) required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { model.close() }
    }
}

struct WatchStartSheet: View {
    @ObservedObject var model: WatchStartModel
    /// Icons arrive while the sheet is open. The runtime itself changes with every step of a page's loading.
    @ObservedObject var favicons: BrowserFaviconStore
    let close: () -> Void
    @FocusState private var editing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var text: Color { Color(uiColor: .pairxText) }
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var background: Color { Color(uiColor: .appBackground) }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(background.ignoresSafeArea())
                .navigationTitle(Strings.Browser.watchTogether)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(action: close) { Image(systemName: "xmark") }
                            .tint(.primary)
                            .accessibilityLabel(Strings.Common.close)
                    }
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .asking:
            ProgressView().accessibilityLabel(Strings.Common.loading)
        case .unreachable:
            ScrollView {
                VStack(spacing: 14) {
                    Text(Strings.Browser.watchErrorUnavailable).multilineTextAlignment(.center).foregroundStyle(muted)
                    Button(Strings.Common.retry) { model.load() }.glassButton()
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .padding(.top, 40)
            }
        case .running:
            ScrollView {
                Text(Strings.Browser.watchRunningNote)
                    .foregroundStyle(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bar {
                    button(Strings.Browser.watchJoin, enabled: true, action: model.join)
                    leavesNote
                }
            }
        case .start:
            start
        }
    }

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(model.note).foregroundStyle(text).fixedSize(horizontal: false, vertical: true)
                field
                if let current = model.current {
                    ProfileGroup(Strings.Browser.watchStartCurrent) { row(current) }
                }
                if !model.recent.isEmpty {
                    ProfileGroup(Strings.Browser.watchStartRecent) {
                        ForEach(Array(model.recent.enumerated()), id: \.element.url) { index, page in
                            if index > 0 { ProfileDivider(inset: 58) }
                            row(page)
                        }
                    }
                }
                // At the largest sizes the bar would take half of the sheet: the note goes with the content.
                if typeSize.isAccessibilitySize { inviteNote }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(model.working)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bar {
                button(Strings.Browser.watchStartAndInvite, enabled: canStart) {
                    editing = false
                    model.start()
                }
                if !typeSize.isAccessibilitySize { inviteNote }
                leavesNote
            }
        }
        .confirmationDialog(Strings.Browser.chooseEngineTitle, isPresented: $model.choosingEngine, titleVisibility: .visible) {
            ForEach(BrowserSearchEngine.allCases) { engine in Button(engine.title) { model.choose(engine) } }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: {
            Text(Strings.Browser.chooseEngineNote)
        }
    }

    private var canStart: Bool {
        switch model.choice {
        case .page, .searchWithoutEngine: return true
        case .nothing, .unsupported: return false
        }
    }

    @ViewBuilder private var leavesNote: some View {
        if !model.leavesChat.isEmpty {
            Text(Strings.Browser.watchStartLeaves(model.leavesChat)).font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center)
        }
    }

    private var inviteNote: some View {
        Text(Strings.Browser.watchStartInviteNote).font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted).accessibilityHidden(true)
                TextField(Strings.Browser.watchStartField, text: $model.text, prompt: Text(Strings.Browser.watchStartField).foregroundColor(muted))
                    .foregroundStyle(text)
                    .focused($editing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.webSearch)
                    // Only the button starts anything: «Done» puts the keyboard away.
                    .submitLabel(.done)
                    .frame(minHeight: 48)
                if !model.text.isEmpty {
                    Button { model.text = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(muted).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Strings.Common.clear)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, model.text.isEmpty ? 16 : 2)
            .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            if model.choice == .unsupported {
                Text(Strings.Browser.watchPageUnsupported).font(.footnote).foregroundStyle(muted).padding(.horizontal, 16)
            }
        }
    }

    private func row(_ page: WatchStartPage) -> some View {
        let host = BrowserAddress.displayHost(for: page.url)
        let title = page.title.isEmpty ? host : page.title
        let selected = model.picked == page
        return Button {
            editing = false
            model.pick(page)
        } label: {
            HStack(spacing: 12) {
                BrowserSiteIconView(icon: model.icon(for: page), title: title, host: host, size: 30, cornerRadius: 8, font: .footnote.weight(.semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(text).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    if title != host { Text(host).font(.footnote).foregroundStyle(muted).lineLimit(1) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxAccent))
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 8) {
            if let problem = model.problem {
                Text(problem).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            content()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(background.ignoresSafeArea(edges: .bottom))
    }

    private func button(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(model.working ? 0 : 1)
                if model.working { ProgressView() }
            }
            .frame(maxWidth: .infinity)
        }
        .appButton(prominent: true)
        .disabled(!enabled || model.working)
        .accessibilityLabel(title)
        .accessibilityValue(model.working ? Strings.Common.loading : "")
    }
}
