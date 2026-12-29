import SwiftUI
import UIKit

extension ChatHostController {
    /// «Переслать в…» a community: its chats in a sheet (ForwardChannelsSheet); the one picked gets the messages and opens,
    /// as a chat picked from the list does.
    func forwardToCommunity(_ spaceID: String, messages: [String]) {
        guard let session, !messages.isEmpty else { return }
        let store = session.store
        // The sheet still takes taps as it goes down: the messages go once.
        var sent = false
        let sheet = ForwardChannelsController(rootView: AnyView(ForwardChannelsSheet(store: store, spaceID: spaceID) { space, section in
            guard !sent else { return }
            sent = true
            store.forward(messages, to: SpaceLayout.conversation(space, section))
        }.environment(\.colorScheme, session.current.dark ? .dark : .light).pairxTint()))
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        var top: UIViewController = attachmentPresenter.navigationController ?? self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let presenter = top
        presenter.whenFree { presenter.present(sheet, animated: true) }
    }
}

/// The sheet of a community's chats: a finger drawn across a row sends nothing (PickerSwipe); the sheet goes down as any.
private final class ForwardChannelsController: UIHostingController<AnyView> {
    private var swipe: PickerSwipe?

    override func viewDidLoad() {
        super.viewDidLoad()
        swipe = PickerSwipe(on: view) {}
        swipe?.isEnabled = true
    }
}
