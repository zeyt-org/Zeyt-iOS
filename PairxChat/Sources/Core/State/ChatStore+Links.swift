import Foundation

/// Link previews in the composer (`link_preview`): the text's first link gets
/// its card from the server half a second after the typing stops; the user may close it, and the message then goes
/// without one.
extension ChatStore {
    /// The server fetches cards and messages carry theirs.
    public var linkPreviewsSupported: Bool { client.supports("link_previews") || demo != nil }

    /// The composer's text changed: the card follows its first link.
    func composeLink(_ text: String) {
        guard linkPreviewsSupported, let chat = selected?.id else { return }
        if composerLinkChat != chat { resetLink(); composerLinkChat = chat }
        let url = LinkPreview.firstLink(in: text)
        guard url != composerLinkURL else { return }
        composerLinkURL = url
        if composerLink != nil { composerLink = nil; notify() }
        debounce["link"]?.cancel()
        guard let url, url != closedLinkURL else { return }
        // In a protected (or not-yet-verified open) chat the server is never asked: it would learn the address. The device reads the page
        // itself, through the relay — or there is no card.
        if isClosed(chat) {
            guard sealedLinkCardsEnabled else { return }
            debounced("link", 0.5) { [weak self] in
                guard let self else { return }
                let found = await self.sealedLinkCard(url)
                guard self.composerLinkURL == url, self.composerLinkChat == chat else { return }
                self.composerLink = found
                self.notify()
            }
            return
        }
        debounced("link", 0.5) { [weak self] in
            guard let self else { return }
            let found = try? await self.client.request("link_preview", ["url": url], as: LinkPreviewResult.self)
            guard self.composerLinkURL == url, self.composerLinkChat == chat else { return }
            self.composerLink = found?.preview.flatMap { $0.showable ? $0 : nil }
            self.notify()
        }
    }

    // MARK: Protected chats

    private static let cardsOffKey = "zeyt.e2ee.linkcards.off"
    /// «Карточки ссылок» in the settings: on unless switched off. Off, a link in a protected chat is only a link.
    public var sealedLinkCardsEnabled: Bool { !UserDefaults.standard.bool(forKey: Self.cardsOffKey) }
    public func setSealedLinkCards(_ enabled: Bool) {
        UserDefaults.standard.set(!enabled, forKey: Self.cardsOffKey)
        if !enabled { sealedLinkCards = [:]; if sealsInto(selected), composerLink != nil { composerLink = nil } }
        notify()
    }
    /// Whether this system can fetch a card through the relay at all (the system's own tunnel is iOS 17's).
    public var sealedLinkCardsAvailable: Bool {
        if #available(iOS 17.0, macOS 14.0, *) { return true }
        return false
    }

    /// The card of `link`, fetched by this device through the relay within its few seconds; nil when the page gives
    /// nothing, the relay does not answer, or the system is too old. Kept until the message is sent.
    func sealedLinkCard(_ link: String) async -> LinkPreview? {
        if let known = sealedLinkCards[link] { return known.card }
        guard sealedLinkCardsEnabled, let url = URL(string: link), url.scheme?.lowercased() == "https" else { return nil }
        var fetched: (card: LinkCardPage.Card, picture: Data?)?
        if let fetch = sealedLinkFetch {
            fetched = await fetch(url)
        } else if #available(iOS 17.0, macOS 14.0, *) {
            guard connected, let ticket = try? await client.request("link_relay", [:], as: LinkRelayTicket.self), let relay = LinkRelayFetcher(ticket: ticket) else { return nil }
            fetched = try? await relay.card(of: url)
        }
        guard let fetched, !fetched.card.isEmpty else { return nil }
        // The picture as this app sends any photo: an upright JPEG of a bounded size, nothing of the site's file kept.
        let picture = fetched.picture.flatMap { MediaSending.linkPicture($0) }
        let size = picture.flatMap(MediaSending.pixelSize)
        let card = LinkPreview(id: "", url: link, site_name: fetched.card.siteName ?? url.host, title: fetched.card.title, description: fetched.card.description,
                               photo: size.map { .init(width: $0.width, height: $0.height) })
        guard card.showable else { return nil }
        if sealedLinkCards.count > 20 { sealedLinkCards = [:] }
        sealedLinkCards[link] = (card, picture)
        return card
    }

    /// The user closed the card: the message goes without one, and the link is not offered again while it is there.
    public func closeLink() {
        closedLinkURL = composerLinkURL
        composerLink = nil
        notify()
    }

    /// What a send or an edit says of the card: the link the composer showed, or that the user closed it. Without
    /// either the server takes the text's first link itself.
    func linkChoice() -> (link: String?, off: Bool) {
        guard linkPreviewsSupported, composerLinkChat == selected?.id else { return (nil, false) }
        if let url = composerLinkURL, url == closedLinkURL { return (nil, true) }
        return (composerLink?.url, false)
    }

    /// The card of the open chat's composer, nil in another chat.
    public var shownLink: LinkPreview? { composerLinkChat == selected?.id ? composerLink : nil }

    func resetLink() {
        debounce["link"]?.cancel()
        composerLink = nil; composerLinkURL = nil; closedLinkURL = nil; composerLinkChat = nil
    }
}
