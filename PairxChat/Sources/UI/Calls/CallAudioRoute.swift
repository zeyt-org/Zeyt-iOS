import AVFoundation
import AVKit
import SwiftUI

/// Where the call's sound goes, for the screens: what plays now, and whether there is anything to choose from besides the phone.
/// With the earpiece and the speaker alone the call's button toggles (`CallStore.toggleSpeaker`); with a headset or a car it opens
/// the system's own list of devices (`callRoutePicker`), as in FaceTime and the Phone app.
///
/// It also keeps the call true to the route when that is changed outside the app — in the system's panel, by AirPods put in:
/// `CallStore.speakerOn` follows. The session itself is CallAudio's; nothing here touches it.
@MainActor final class CallAudioRoutes: ObservableObject {
    static let shared = CallAudioRoutes()

    @Published private(set) var current = CallAudioOutput(.earpiece)
    /// A headset or a car is connected, so the button opens the system's list.
    @Published private(set) var hasChoice = false
    /// The system's list is on screen: the call's controls stay while it is.
    @Published fileprivate(set) var picking = false
    /// The route changed (CallDevice: the screen at the ear).
    var onChange: (() -> Void)?

    /// The sound comes from the phone's own earpiece now.
    var atEar: Bool { CallAudio.active && current.kind == .earpiece }
    /// What the button is captioned with: the device by its own name.
    var title: String {
        switch current.kind {
        case .speaker: return Strings.Calls.speaker
        case .earpiece: return Strings.Calls.audioEarpiece
        default: return current.name.isEmpty ? Strings.Calls.audioDevice : current.name
        }
    }

    private weak var store: CallStore?
    private var speakerShown = false
    private var observers: [NSObjectProtocol] = []

    /// The call now (nil once it is over). Told of every change of the call, it asks iOS only when the call's own button moved.
    func update(_ store: CallStore?) {
        let new = self.store !== store
        self.store = store
        guard let store else {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            CallAudio.onOutput = nil
            hasChoice = false; picking = false
            return
        }
        if new, observers.isEmpty { observe() }
        if new || speakerShown != store.speakerOn { refresh() }
    }

    private func observe() {
        CallAudio.onOutput = { [weak self] in self?.refresh() }
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated { CallAudio.routeChanged(reason) }
        })
        // A headset connected or gone while the speaker plays changes no route, only the choice.
        if #available(iOS 26.0, *) {
            observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.availableInputsChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    private func refresh() {
        guard let store else { return }
        speakerShown = store.speakerOn
        if ChatRuntime.shared.session?.config.preview == true {
            // The demo has no session of its own to ask: the button's word, and the AirPods it was launched with.
            let airPods = DemoCallMedia.airPods ? CallAudioOutput(.bluetooth, name: "AirPods Pro") : nil
            set(store.speakerOn ? CallAudioOutput(.speaker) : airPods ?? CallAudioOutput(.earpiece), choice: airPods != nil)
        } else {
            let output = CallAudio.output
            set(output, choice: CallAudio.external != nil)
            // Before CallKit hands the session over the phone's route is not the call's yet.
            if CallAudio.active { store.speakerMoved(output.kind == .speaker) }
        }
        onChange?()
    }

    private func set(_ output: CallAudioOutput, choice: Bool) {
        if current != output { current = output }
        if hasChoice != choice { hasChoice = choice }
    }
}

extension View {
    /// Makes a button of the call the system's list of audio devices while there is one to choose from: the list's own control
    /// (AVRoutePickerView, the only way an app may open it) lies over the button unseen and takes its touches; without a choice
    /// the button is itself. `pressed` follows the finger, as the button under it does not feel it.
    func callRoutePicker(pressed: Binding<Bool> = .constant(false)) -> some View { modifier(CallRoutePickerOver(pressed: pressed)) }
}

private struct CallRoutePickerOver: ViewModifier {
    @ObservedObject private var routes = CallAudioRoutes.shared
    @Binding var pressed: Bool
    func body(content: Content) -> some View {
        content
            // One button for VoiceOver, not two: the list's own.
            .accessibilityElement(children: routes.hasChoice ? .ignore : .contain)
            .accessibilityHidden(routes.hasChoice)
            .overlay {
                if routes.hasChoice {
                    CallRoutePicker(value: routes.title) { pressed = $0 }
                        .onDisappear { pressed = false }
                }
            }
    }
}

private struct CallRoutePicker: UIViewRepresentable {
    let value: String
    let onPress: (Bool) -> Void
    func makeUIView(context: Context) -> CallRoutePickerView { CallRoutePickerView() }
    func updateUIView(_ view: CallRoutePickerView, context: Context) {
        view.onPress = onPress
        view.accessibilityLabel = Strings.Calls.audioOutput
        view.accessibilityValue = value
    }
}

/// The system's route button, invisible and as large as the view: a touch anywhere in it is the button's.
final class CallRoutePickerView: UIView, AVRoutePickerViewDelegate {
    private let picker = AVRoutePickerView()
    var onPress: ((Bool) -> Void)?
    private weak var wired: UIControl?

    override init(frame: CGRect) {
        super.init(frame: frame)
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.delegate = self
        addSubview(picker)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        picker.frame = bounds
        wire()
    }

    /// Looked for again at a touch: the picker may build its control later than its first layout.
    private func wire() {
        guard wired == nil, let control = Self.control(in: picker) else { return }
        wired = control
        control.addTarget(self, action: #selector(down), for: [.touchDown, .touchDragEnter])
        control.addTarget(self, action: #selector(up), for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
    }

    @objc private func down() { onPress?(true) }
    @objc private func up() { onPress?(false) }

    /// The picker's own control where it has one; the picker itself should a later iOS build it otherwise.
    private static func control(in view: UIView) -> UIControl? {
        for child in view.subviews { if let found = child as? UIControl ?? control(in: child) { return found } }
        return nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, bounds.contains(point) else { return nil }
        wire()
        return wired ?? picker.hitTest(convert(point, to: picker), with: event) ?? picker
    }

    override func accessibilityActivate() -> Bool {
        wire()
        guard let wired else { return false }
        wired.sendActions(for: .touchUpInside)
        return true
    }

    func routePickerViewWillBeginPresentingRoutes(_ view: AVRoutePickerView) { CallAudioRoutes.shared.picking = true }
    func routePickerViewDidEndPresentingRoutes(_ view: AVRoutePickerView) { CallAudioRoutes.shared.picking = false }
}
