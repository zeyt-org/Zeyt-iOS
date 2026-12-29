import AVKit
import SwiftUI
import UIKit

// A call with video that is not on screen keeps its picture (as WhatsApp does): minimized, its screen
// folds into a small picture over the app instead of the capsule (CallContainerController); with the app left, the system's
// picture in picture, of the same shape and with the same picture, over everything else.

/// Whom the call's small window shows, and whether it is their shown screen.
struct CallFeatured {
    let person: CallParticipant
    let screen: Bool
}

extension CallScreenModel {
    /// A personal call shows the peer. A video chat shows the person a tap made large, else a shown screen, else the one who
    /// speaks (`spotlight`), else someone with a camera.
    var featured: CallFeatured? {
        guard !store.phase.ended else { return nil }
        let remotes = store.remotes
        guard store.isGroup else {
            guard let peer = store.peer else { return CallFeatured(person: store.local, screen: false) }
            return CallFeatured(person: peer, screen: peer.screenOn)
        }
        if let pinned, let person = store.everyone.first(where: { $0.id == pinned }) { return CallFeatured(person: person, screen: false) }
        if let presenter = store.presenters.first { return CallFeatured(person: presenter, screen: true) }
        if let spotlight, let person = remotes.first(where: { $0.id == spotlight }) { return CallFeatured(person: person, screen: false) }
        return CallFeatured(person: remotes.first(where: \.cameraOn) ?? remotes.first ?? store.local, screen: false)
    }

    /// The call has a picture to keep on screen: someone's camera or a shown screen.
    var hasPicture: Bool { !store.phase.ended && (store.anyCamera || !store.presenters.isEmpty) }
}

/// The small window's measures. One shape everywhere: minimized in the app and out of it in the system's picture in picture.
enum CallMiniLayout {
    /// A camera's window, and a shown screen's.
    static let tall = CGSize(width: 116, height: 164)
    static let wide = CGSize(width: 184, height: 116)
    /// My camera in the window's top right corner.
    static let corner = CGSize(width: 36, height: 52)
    static let cornerInset: CGFloat = 6
    static let radius: CGFloat = 18

    @MainActor static func size(_ model: CallScreenModel) -> CGSize { model.featured?.screen == true ? wide : tall }

    /// The window of a personal call shows the call's screen scaled to the window's width and cropped to its middle: this is
    /// that scale, and where the crop begins on the screen.
    static func crop(_ screen: CGSize) -> (scale: CGFloat, top: CGFloat) {
        let scale = tall.width / max(screen.width, 1)
        return (scale, (screen.height - tall.height / scale) / 2)
    }

    /// Where on the call's screen the window's corner camera is seen.
    static func cornerOnScreen(_ screen: CGSize) -> CGRect {
        let crop = crop(screen)
        return CGRect(x: (tall.width - cornerInset - corner.width) / crop.scale, y: cornerInset / crop.scale + crop.top,
                      width: corner.width / crop.scale, height: corner.height / crop.scale)
    }

    /// The part of the call's screen the window shows, for a window of `size`: as wide as the screen, in its middle.
    static func band(_ size: CGSize, in screen: CGRect) -> CGRect {
        let height = screen.width * size.height / max(size.width, 1)
        return CGRect(x: screen.minX, y: screen.midY - height / 2, width: screen.width, height: height)
    }
}

extension CallScreenModel {
    /// A personal call with cameras: its small window is a crop of its screen, and the two change into each other with no seam.
    var band: Bool { !store.isGroup && !peerScreen && hasPicture }
}

/// The picture of the small window. A personal call: the middle of its screen — the same background, scaled — with the
/// corner camera at the top right. A video chat or a shown screen: one person or the screen, with a name in a video chat.
struct CallMiniView: View {
    @ObservedObject var model: CallScreenModel
    /// In the system's picture in picture: the system rounds and frames the window itself.
    var system = false

    var body: some View {
        let store = model.store
        ZStack {
            Color.black
            if model.band {
                GeometryReader { geometry in
                    let full = model.screenSize
                    CallDirectBackground(model: model)
                        .frame(width: full.width, height: full.height)
                        .scaleEffect(geometry.size.width / max(full.width, 1))
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                .clipped()
                if model.staged, let person = model.cornerCameras.last {
                    CallVideo(model: model, participant: person, compact: true, layer: true)
                        .frame(width: CallMiniLayout.corner.width, height: CallMiniLayout.corner.height)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                        .padding(CallMiniLayout.cornerInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            } else if let featured = model.featured {
                picture(featured)
                if store.isGroup {
                    name(featured.person).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: system ? 0 : CallMiniLayout.radius, style: .continuous))
        .overlay { if !system { RoundedRectangle(cornerRadius: CallMiniLayout.radius, style: .continuous).strokeBorder(.white.opacity(0.16)) } }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func picture(_ featured: CallFeatured) -> some View {
        let person = featured.person
        if featured.screen {
            CallSharedScreen(model: model, participant: person, layer: true)
        } else if person.cameraOn {
            CallVideo(model: model, participant: person, compact: true, layer: true)
        } else {
            CallBackdrop(name: CallImages.face(person), avatarURL: person.avatarURL, blur: 30, id: person.userID)
                .overlay(CallAvatar(name: CallImages.face(person), avatarURL: person.avatarURL, size: 52, id: person.userID))
        }
    }

    private func name(_ person: CallParticipant) -> some View {
        HStack(spacing: 4) {
            if !person.micOn { Image(systemName: "mic.slash.fill").foregroundStyle(.red) }
            Text(person.isLocal ? Strings.Chat.you : person.name).lineLimit(1)
        }
        .font(Font.caption2.weight(.semibold)).foregroundStyle(.white)
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(.black.opacity(0.45), in: Capsule())
        .padding(6)
    }
}

/// What a folded call's screen shows over itself (CallContainerController): nothing for a personal call, whose folded screen
/// is the small picture already; one person or the shown screen for a video chat or a shown screen.
struct CallFoldedOverlay: View {
    @ObservedObject var model: CallScreenModel
    var body: some View {
        if model.band || !model.hasPicture { Color.clear } else { CallMiniView(model: model, system: true) }
    }
}

/// What the system's picture in picture shows: the small window itself, drawn at its own size and scaled to the system's
/// window, so that the two are one picture at two sizes.
struct CallPictureContent: View {
    @ObservedObject var model: CallScreenModel
    var body: some View {
        let reference = CallMiniLayout.size(model)
        GeometryReader { geometry in
            CallMiniView(model: model, system: true)
                .frame(width: reference.width, height: reference.height)
                .scaleEffect(geometry.size.width / reference.width, anchor: .topLeading)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
    }
}

/// The system's picture in picture for a call (AVKit's video call kind): armed while the call has a picture, it starts by
/// itself as the app is left and ends as the app comes back. The camera goes on being sent meanwhile
/// (LiveKitCallMedia.allowCameraInBackground).
///
/// The picture flies out of `source` and back into it, and has the small window's shape in every case. `source` is the
/// small window while the call is minimized, and else the part of the call's screen that the window would show
/// (CallContainerController.anchor), where the folded screen shows the same picture: nothing jumps on either way.
@MainActor final class CallPictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private var content: AVPictureInPictureVideoCallViewController?
    private weak var source: UIView?
    private weak var model: CallScreenModel?
    /// The picture is out of the app, or on its way out or back.
    private(set) var isOut = false
    /// `isOut` changed: CallCenter folds or unfolds the call's screen.
    var onChange: (() -> Void)?
    /// The person asked for the call with the picture's own button; the picture flies back after this returns.
    var onRestore: (() -> Void)?
    /// The picture is back in its place and gone.
    var onStop: (() -> Void)?

    /// Nothing given, or no picture to show: picture in picture is taken down.
    func update(model: CallScreenModel?, source: UIView?) {
        // While the picture is out of the app, or flying back into it, nothing is taken down or set up anew: the system is
        // animating this very controller, and a new one under it made the pictures jump. `onStop` comes back here.
        if controller != nil, isOut, model != nil, model === self.model { resize(); return }
        guard AVPictureInPictureController.isPictureInPictureSupported(), let model, let source, model.hasPicture else { stop(); return }
        if controller != nil, self.source === source, self.model === model { resize(); return }
        stop()
        let content = AVPictureInPictureVideoCallViewController()
        content.preferredContentSize = CallMiniLayout.size(model)
        content.view.backgroundColor = .black
        let host = UIHostingController(rootView: CallPictureContent(model: model))
        host.view.backgroundColor = .black
        // The picture fills the system's window to its edges, wherever that window stands on the screen.
        if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
        content.addChild(host)
        host.view.frame = content.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.view.addSubview(host.view)
        host.didMove(toParent: content)
        let controller = AVPictureInPictureController(contentSource: .init(activeVideoCallSourceView: source, contentViewController: content))
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.delegate = self
        self.controller = controller
        self.content = content
        self.source = source
        self.model = model
        #if canImport(LiveKit)
        (model.media as? LiveKitCallMedia)?.allowCameraInBackground()
        #endif
    }

    /// A screen came on or went: the system's window turns wide or tall, as the small window does.
    private func resize() {
        guard let model, let content else { return }
        let size = CallMiniLayout.size(model)
        if content.preferredContentSize != size { content.preferredContentSize = size }
    }

    private func stop() {
        guard let controller else { return }
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
        controller.delegate = nil
        self.controller = nil
        content = nil
        source = nil
        model = nil
        if isOut { isOut = false; onChange?() }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            guard pictureInPictureController === self.controller else { return }
            self.isOut = true
            self.onChange?()
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            guard pictureInPictureController === self.controller else { return }
            self.isOut = false
            self.onChange?()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            guard pictureInPictureController === self.controller else { return }
            self.isOut = false
            self.onStop?()
        }
    }

    /// The picture's own button: the person wants the call. CallCenter has the call's screen whole before the picture
    /// flies back (`onRestore`), so it lands on the screen it becomes.
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            if pictureInPictureController === self.controller { self.onRestore?() }
            completionHandler(true)
        }
    }
}
