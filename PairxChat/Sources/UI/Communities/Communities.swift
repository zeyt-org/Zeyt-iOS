import Combine
import SwiftUI
import UIKit

/// Where a community's pages go over the chats: its page (a channel of it when a push asked for one), a public one found by its
/// name, «Новое сообщество».
enum CommunityRoute: Hashable {
    /// `section`: a chat to open over the page (a push of it tapped, the strip over a chat).
    case page(String, section: String? = nil, fresh: Bool = false)
    case preview(String)
    case create

    var spaceID: String? { if case .page(let id, _, _) = self { return id } else { return nil } }
}

/// A community over the chat list: its row, the search, «Новое сообщество», a link or a
/// push opens its pages from the chat session; a channel of it opens over them as a chat, and back leads to its page again.
@MainActor final class CommunitiesPresentation: ObservableObject {
    /// Bumped on every change of the chat's store or the photos.
    @Published private(set) var revision = 0
    @Published var dark: Bool
    /// The pages are on screen: they follow the store as it changes.
    var visible = false { didSet { if visible, !oldValue { revision += 1 } } }
    /// Shows a community asked for by a link or a push.
    var show: ((CommunityRoute) -> Void)?
    /// The community's own page (CommunityInfoView), pushed over its chats in the chats' own stack.
    var openInfo: ((CommunityModel) -> Void)?
    /// The top page gives way to another: a community just created or joined instead of the form or the preview.
    var replaceTop: ((CommunityRoute) -> Void)?
    /// The pages of a community I left or lost go, back to what was under them.
    var closeSpace: ((String) -> Void)?
    /// «Новое сообщество»'s sheet goes.
    var closeCreate: (() -> Void)?
    /// A member's page, the person's page every door opens (PersonProfile), over the community.
    var openPerson: ((PersonProfile.Known) -> Void)?
    let account: String
    private(set) weak var session: ChatSession?
    private var unobserve: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    init(account: String, dark: Bool) {
        self.account = account
        self.dark = dark
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .pairxChatSession, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.attach() } },
            center.addObserver(forName: .pairxAvatarsChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.revision += 1 } },
        ]
        attach()
    }

    func teardown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        unobserve?(); unobserve = nil
        session = nil
    }

    private func attach() {
        guard let session = ChatRuntime.shared.session, session !== self.session, session.config.account == account else { return }
        unobserve?()
        self.session = session
        unobserve = session.store.observe { [weak self] in self?.changed() }
        revision += 1
    }

    private func changed() {
        if visible { revision += 1 }
        takePending()
    }

    /// A community joined by a link, or the channel of a push tapped: its page over the chats.
    private func takePending() {
        guard let store, store.spacesState.pendingOpen != nil, let asked = store.takeOpenSpace() else { return }
        show?(.page(asked.space, section: asked.section))
    }

    /// A community just created or joined takes the place of the steps it came from: back leads to the chats, not to the form.
    func replace(with route: CommunityRoute) { replaceTop?(route) }

    /// I left the community or lost it: its pages go.
    func left(_ id: String) { closeSpace?(id) }

    var store: ChatStore? { session?.store }
    var spaces: [SpaceSummary]? { store?.spaces }
    var selfID: String { store?.selfID ?? "" }
    func photo(_ id: String, _ photo: String?) -> String? { session?.spacePhotoURL(id, photo: photo) }

    /// A community's chat opens over its page, as any chat; a voice room's chat too.
    func open(_ space: Space, _ section: SpaceSection) {
        guard let store, !section.isCategory else { return }
        store.openSection(space, section)
    }

    /// The row's second line, as a group's row words its last message: «#общий · Анна: текст», «Вы:» for mine.
    static func activity(_ s: SpaceSummary, selfID: String) -> String {
        guard let text = s.last_text else { return Strings.Empty.noMessages }
        let author = s.last_sender_id == nil ? "" : s.last_sender_id == selfID ? Strings.CommunityRow.youPrefix : s.last_sender_name.map { "\($0): " } ?? ""
        return (s.last_section.map { "#\($0) · " } ?? "") + author + text
    }

    /// «1 240 участников», digits grouped as Russian writes them.
    static func members(_ count: Int) -> String {
        // The language's plural, its number written with the language's grouping («1 240», «1,240»).
        Strings.Chat.membersCount(count).replacingOccurrences(of: String(count), with: number(count))
    }
    /// «1 240», as the settings' count of members says it too.
    static func number(_ count: Int) -> String {
        count.formatted(.number.locale(AppLanguage.locale)).replacingOccurrences(of: "\u{00a0}", with: "\u{202f}")
    }
}

extension View {
    /// Sections close together, so that a community's chats are on its first screen (iOS 17; the system's spacing before).
    @ViewBuilder func compactSections() -> some View {
        // Under the inline title, the header starts at once rather than after the list's empty top band.
        if #available(iOS 17.0, *) { listSectionSpacing(.compact).contentMargins(.top, 4, for: .scrollContent) } else { self }
    }
    /// A plain list's section close to the next.
    @ViewBuilder func tightSection() -> some View {
        if #available(iOS 17.0, *) { listSectionSpacing(.custom(4)) } else { self }
    }
    /// Pairx's background behind a list's cards, as the chat list's, not the system's grouped black.
    func pairxListBackground() -> some View {
        scrollContentBackground(.hidden).background(Color.friendsBackground.ignoresSafeArea())
    }
    /// The rows of such a list on Pairx's surface: put on a Group round the list's content, it reaches every row.
    /// The system's own cells are a neutral grey that looked foreign on the app's blue-grey background. A row that sets its own background (a clear one for a spinner) keeps it.
    func pairxRows() -> some View { listRowBackground(Color.friendsSurface) }
}

/// One community page in the chats' own stack (ChatHostController.showCommunity): pushed as a conversation
/// is, under the system's bar, so that its buttons flow into the next page's and back.
struct CommunityRouteView: View {
    @ObservedObject var model: CommunitiesPresentation
    let route: CommunityRoute
    var bar = CommunityBar()
    var body: some View {
        Group {
            switch route {
            case .page(let id, let section, let fresh): CommunityPageView(tab: model, id: id, asked: section, fresh: fresh, bar: bar)
            case .preview(let name): SpacePreviewView(tab: model, name: name)
            case .create: NavigationStack { CreateCommunityView(tab: model) }
            }
        }
        .environment(\.colorScheme, model.dark ? .dark : .light)
        .pairxTint()
    }
}

/// The system bar of a community page in UIKit's stack. SwiftUI's `navigationTitle` and `toolbar` did not reach the bar of a
/// hosting controller pushed there, so a page sets its title and buttons here, as the person's page does.
@MainActor final class CommunityBar {
    weak var page: UIViewController?
    /// Sets the page's title and buttons now: the page's view gives it when it is drawn, and the page calls it as it is
    /// about to appear (CommunityPageHost), so the bar has them before the push and they flow in with it.
    var prepare: (() -> Void)?
    private var titleHost: UIHostingController<AnyView>?

    /// A view as a button of the bar beside its back button, a tap on it running `tap`: the bar's glass is round it and it
    /// flows into the next page's buttons and back, as a chat's capsule does («как в Телеграме»).
    func title<V: View>(_ view: V, tap: @escaping () -> Void) {
        guard let page else { return }
        let root = AnyView(Button(action: tap) { view }.buttonStyle(.plain))
        let host = titleHost ?? UIHostingController(rootView: root)
        host.rootView = root
        host.view.backgroundColor = .clear
        // Sized here, no wider than the room the buttons on the right leave.
        let room = (page.view.window?.bounds.width ?? UIScreen.main.bounds.width) - 220
        let size = host.sizeThatFits(in: CGSize(width: room, height: 44))
        host.view.frame = CGRect(x: 0, y: 0, width: min(ceil(size.width), room), height: 44)
        host.view.invalidateIntrinsicContentSize()
        if titleHost == nil {
            titleHost = host
            host.view.translatesAutoresizingMaskIntoConstraints = false
            titleWidth = host.view.widthAnchor.constraint(equalToConstant: host.view.frame.width)
            titleWidth?.isActive = true
            host.view.heightAnchor.constraint(equalToConstant: 44).isActive = true
            page.navigationItem.titleView = nil
            left = [UIBarButtonItem(customView: host.view)]
            page.navigationItem.leftItemsSupplementBackButton = true
            page.navigationItem.leftBarButtonItems = left
        }
        titleWidth?.constant = host.view.frame.width
    }
    private var titleWidth: NSLayoutConstraint?
    /// Plain words as the title, or none.
    func title(_ text: String?) {
        guard let page, page.navigationItem.title != text else { return }
        page.navigationItem.title = text
    }
    func right(_ items: [UIBarButtonItem]) {
        right = items
        page?.navigationItem.rightBarButtonItems = items
    }
    /// The buttons set here: on iOS 27 SwiftUI writes its own empty set over them once as the page comes in, and a community
    /// already read has nothing new to set them again. The page puts the same ones back before that is drawn (CommunityPageHost).
    private var left: [UIBarButtonItem] = [], right: [UIBarButtonItem] = []
    func restore() {
        guard let item = page?.navigationItem else { return }
        if !left.isEmpty, item.leftBarButtonItems?.isEmpty != false {
            item.leftItemsSupplementBackButton = true
            item.leftBarButtonItems = left
        }
        if !right.isEmpty, item.rightBarButtonItems?.isEmpty != false { item.rightBarButtonItems = right }
    }
    /// A button of the bar running `action`.
    static func button(_ symbol: String, label: String, action: @escaping () -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: UIImage(systemName: symbol), primaryAction: UIAction { _ in action() })
        item.accessibilityLabel = label
        return item
    }
    /// «⋯» with a menu made anew each time it opens, so that it says how things are now.
    static func menu(label: String, _ elements: @escaping () -> [UIMenuElement]) -> UIBarButtonItem {
        let menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in done(elements()) }])
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu)
        item.accessibilityLabel = label
        return item
    }
}
