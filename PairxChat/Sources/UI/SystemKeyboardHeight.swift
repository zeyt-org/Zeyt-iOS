import UIKit

/// The system keyboard's height as last seen on screen, home indicator included: the panels that stand in for it (the
/// stickers, the attachments) take the same height, so switching between them and the keyboard moves nothing.
@MainActor enum SystemKeyboardHeight {
    /// Until the keyboard has been seen: about an iPhone's with a home indicator.
    static private(set) var current: CGFloat = 336
    private static var observer: NSObjectProtocol?
    /// Who may have a panel of ours up in place of the keyboard (its height is not the system's), each asked in turn.
    private static var panels: [() -> Bool] = []
    static func watch(_ shown: @escaping () -> Bool) { panels.append(shown) }
    private static func customShown() -> Bool { panels.contains { $0() } }

    static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { note in
            guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            MainActor.assumeIsolated {
                // A keyboard going away, a floating or hardware one (a thin bar) tells nothing of its height.
                guard !customShown(), frame.height > 170, frame.maxY >= UIScreen.main.bounds.height - 1 else { return }
                current = frame.height
            }
        }
    }
}
