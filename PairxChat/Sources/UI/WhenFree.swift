import UIKit
import ObjectiveC

/// A tap made while the last screen is still sliding away is not lost.
///
/// UIKit presents nothing over a controller whose screen is on its way out, and `presentedViewController` stays set until the
/// animation ends. So `guard presentedViewController == nil` threw the tap away for as long as the closing took: «+» closed
/// and pressed again did nothing. A button that opens a screen asks here instead.
@MainActor extension UIViewController {
    /// On its way out, or gone and only still counted as presented (inside the completion of a `dismiss`). A menu counts too:
    /// its row runs as it folds.
    var isLeaving: Bool {
        if isBeingDismissed || String(describing: type(of: self)).hasPrefix("_UIContextMenu") { return true }
        return !isBeingPresented && presentedViewController == nil && viewIfLoaded?.window == nil
    }

    /// Something really stands over this controller: a screen on its way out does not count.
    var isCovered: Bool { presentedViewController.map { !$0.isLeaving } ?? false }

    /// Runs `action` now, or as soon as the screen on its way out is gone. Of several taps in that time the last one counts,
    /// whichever controller each was asked of. Under a screen that stays, nothing runs, as before. `action` checks its own
    /// state again: a moment may have passed.
    /// `tap`: a person asked for it. What comes by itself (a notice, an invite) neither replaces a tap nor is replaced by one.
    /// `turnsBack`: `action` presents a screen with a zoom transition, as the leaving one has. iOS 26 turns the leaving screen
    /// into the new one at once (tried in a simulator: 2–4 ms instead of 0.9 s), so there is nothing to wait for. Such an
    /// `action` must not check `presentedViewController` or ask `whenFree` again.
    func whenFree(tap: Bool = true, turnsBack: Bool = false, _ action: @escaping @MainActor () -> Void) {
        guard let leaving = presentedViewController else { action(); return }
        guard leaving.isLeaving else { return }
        if #available(iOS 26.0, *), turnsBack, leaving.isBeingDismissed, leaving.preferredTransition != nil,
           leaving.transitionCoordinator?.isInteractive != true { action(); return }
        // Kept by the screen that goes: the chat, its navigation and the root all wait for the same one.
        if let queue = objc_getAssociatedObject(leaving, &waitingKey) as? WaitingActions { queue.add(self, tap: tap, action); return }
        let queue = WaitingActions()
        queue.add(self, tap: tap, action)
        objc_setAssociatedObject(leaving, &waitingKey, queue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        Task { @MainActor [weak self, weak leaving] in
            // Frame by frame: a completion comes while the screen still counts as presented. A closing takes well under 3 s.
            for _ in 0..<180 {
                try? await Task.sleep(nanoseconds: 16_000_000)
                guard let self, let leaving, self.presentedViewController === leaving else { queue.run(); break }
                // A swipe down let go halfway: the screen stays, and the tap under it is void.
                if !leaving.isLeaving { break }
            }
            if let leaving { objc_setAssociatedObject(leaving, &waitingKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
        }
    }
}

/// What waits for one screen to go.
@MainActor private final class WaitingActions {
    private struct Waiting { weak var owner: UIViewController?; let action: @MainActor () -> Void }
    private var tap: Waiting?
    private var others: [Waiting] = []

    func add(_ owner: UIViewController, tap: Bool, _ action: @escaping @MainActor () -> Void) {
        if tap { self.tap = Waiting(owner: owner, action: action) } else { others.append(Waiting(owner: owner, action: action)) }
    }

    /// The tap first: what comes by itself does not get in its way, and is not shown under what it opened.
    func run() {
        let all = [tap].compactMap { $0 } + others
        tap = nil; others = []
        for waiting in all {
            guard let owner = waiting.owner, owner.viewIfLoaded?.window != nil, owner.presentedViewController == nil else { continue }
            waiting.action()
        }
    }
}
@MainActor private var waitingKey: UInt8 = 0
