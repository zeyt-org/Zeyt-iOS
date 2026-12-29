import SwiftUI
import UIKit

extension BrowserRuntime {
    /// The way out of a Watch Together room, the same from the browser and from the chat: out of the room, and back to the
    /// chats when the browser is on screen. The caller asks first when `watch.exitNeedsChoice`.
    func exitWatchRoom(endForEveryone: Bool = false) {
        let onScreen = isPresented || isSplitMode
        let roomTab = tabs.first { $0.id == watchTabID && ($0.url == nil || $0.id == tabOpenedForRoom) }?.id
        showingWatchSheet = false
        if endForEveryone, watch.exitNeedsChoice { closeWatchRoom() }
        // Also after ending it for everyone: the person is out at once, whether or not the server's answer comes.
        leaveWatchRoom()
        if onScreen { minimize() }
        // Nothing of the room is left over the chats. A page the person had open before it stays, like any other; one
        // opened for the room is still in the history.
        if let roomTab { closeTab(roomTab) }
    }
}

/// Leaves the room in one tap; a host with others in it first chooses between leaving and ending it for everyone.
struct BrowserWatchExitButton<Label: View>: View {
    @ObservedObject var runtime: BrowserRuntime
    @ViewBuilder let label: () -> Label

    @State private var choosing = false

    var body: some View {
        Button {
            if runtime.watch.exitNeedsChoice { choosing = true } else { runtime.exitWatchRoom() }
        } label: {
            label()
        }
        .alert(Strings.Browser.watchExitTitle, isPresented: $choosing) {
            Button(Strings.Browser.watchExit) { runtime.exitWatchRoom() }
            Button(Strings.Browser.watchCloseRoom, role: .destructive) { runtime.exitWatchRoom(endForEveryone: true) }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: {
            Text(Strings.Browser.watchExitMessage)
        }
    }
}
