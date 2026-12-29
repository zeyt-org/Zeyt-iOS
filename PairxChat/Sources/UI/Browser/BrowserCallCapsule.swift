import Combine
import SwiftUI
import UIKit

/// Screen edge to which `BrowserCallCapsule` can be tucked while browsing or watching together.
enum BrowserCallCapsuleEdge: Equatable {
    case leading
    case trailing
}

/// Compact floating Liquid Glass call capsule displayed at the top of the built-in browser whenever a
/// Zeyt call is active (`CallCenter.shared.store != nil && !store.phase.ended`).
///
/// Registers a strip token with `CallCenter.shared.strip(_:shown:)` while visible and active so the
/// system-wide floating green `CallCapsuleController` window stays hidden and never overlaps.
/// Supports horizontal drag-to-tuck to either screen edge as a slim edge tab, plus full VoiceOver actions.
struct BrowserCallCapsule: View {
    let horizontalPadding: CGFloat

    @StateObject private var observer = BrowserCallCapsuleObserver()
    @State private var tuckedEdge: BrowserCallCapsuleEdge?
    @State private var dragOffset: CGFloat = 0
    @State private var pulseActive = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    private static let tuckThreshold: CGFloat = 44
    private static let tuckVelocityThreshold: CGFloat = 88
    private static let expandThreshold: CGFloat = 24
    private static let expandVelocityThreshold: CGFloat = 48

    init(horizontalPadding: CGFloat = 12) {
        self.horizontalPadding = horizontalPadding
    }

    var body: some View {
        ZStack {
            if observer.hasActiveCall {
                HStack(spacing: 0) {
                    if let edge = tuckedEdge {
                        if edge == .trailing { Spacer(minLength: 0) }
                        tuckedTab(edge: edge)
                            .transition(.move(edge: edge == .leading ? .leading : .trailing).combined(with: .opacity))
                        if edge == .leading { Spacer(minLength: 0) }
                    } else {
                        Spacer(minLength: 0)
                        expandedCapsule
                            .padding(.horizontal, horizontalPadding)
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                        Spacer(minLength: 0)
                    }
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.84), value: tuckedEdge)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: observer.hasActiveCall)
        .onAppear {
            observer.start()
            startPulseIfNeeded()
        }
        .onDisappear {
            observer.stop()
            pulseActive = false
        }
        .onChange(of: observer.hasActiveCall) { active in
            if active {
                startPulseIfNeeded()
            } else {
                tuckedEdge = nil
                dragOffset = 0
                pulseActive = false
            }
        }
        .onChange(of: reduceMotion) { reduced in
            if reduced {
                pulseActive = false
            } else if observer.hasActiveCall {
                startPulseIfNeeded()
            }
        }
    }

    // MARK: - Expanded Capsule

    private var expandedCapsule: some View {
        HStack(spacing: 2) {
            Button {
                observer.expandCall()
            } label: {
                HStack(spacing: 8) {
                    statusDot(size: 8, allowPulse: true)
                    Text(observer.statusText)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color(uiColor: .pairxText))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Strings.Browser.callExpand)
            .accessibilityValue(callAccessibilityValue)
            .accessibilityAction(named: Strings.Browser.callCollapseCapsule) {
                tuck(to: .trailing)
            }

            Rectangle()
                .fill(Color(uiColor: .separator).opacity(0.45))
                .frame(width: 0.5, height: 20)
                .accessibilityHidden(true)

            Button {
                toggleMic()
            } label: {
                ZStack {
                    if !observer.micOn {
                        Circle()
                            .fill(Color.red.opacity(scheme == .dark ? 0.28 : 0.16))
                            .frame(width: 34, height: 34)
                    }
                    Image(systemName: observer.micOn ? "mic.fill" : "mic.slash.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(observer.micOn ? Color(uiColor: .pairxText) : .red)
                }
                .opacity(observer.micLocked ? 0.55 : 1)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(observer.micOn ? Strings.Browser.callMuteMic : Strings.Browser.callUnmuteMic)
            .accessibilityValue(observer.micOn ? Strings.Browser.callMicLiveStatus : Strings.Browser.callMicMutedStatus)
            .accessibilityAddTraits(observer.micOn ? [] : .isSelected)

            Button {
                toggleSpeaker()
            } label: {
                ZStack {
                    if observer.speakerOn {
                        Circle()
                            .fill(Color(uiColor: .pairxAccentFill))
                            .frame(width: 34, height: 34)
                    }
                    Image(systemName: observer.speakerOn ? "speaker.wave.2.fill" : "speaker.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(observer.speakerOn ? Color(uiColor: .pairxOnAccentFill) : Color(uiColor: .pairxMuted))
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(observer.speakerOn ? Strings.Browser.callSpeakerOff : Strings.Browser.callSpeakerOn)
            .accessibilityAddTraits(observer.speakerOn ? .isSelected : [])
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 44)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .modifier(BrowserGlassCapsule())
        .offset(x: dragOffset)
        .simultaneousGesture(expandedDragGesture)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Side-Tucked Edge Tab

    private func tuckedTab(edge: BrowserCallCapsuleEdge) -> some View {
        let chevronName: String = {
            let pointsRight = (edge == .leading) != (layoutDirection == .rightToLeft)
            return pointsRight ? "chevron.right" : "chevron.left"
        }()

        return Button {
            expandFromEdge()
        } label: {
            VStack(spacing: 4) {
                statusDot(size: 6, allowPulse: false)
                Image(systemName: observer.micOn ? "mic.fill" : "mic.slash.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(observer.micOn ? .green : .red)
                Image(systemName: chevronName)
                    .font(.caption2.weight(.bold))
                    .imageScale(.small)
                    .foregroundStyle(Color(uiColor: .pairxMuted))
            }
            .dynamicTypeSize(.medium ... .large)
            .frame(width: 34, height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(BrowserCallEdgeTabSurface(edge: edge))
        .offset(x: dragOffset)
        .simultaneousGesture(tuckedDragGesture(edge: edge))
        .accessibilityLabel(Strings.Browser.callExpandCapsule)
        .accessibilityValue(callAccessibilityValue)
        .accessibilityAction(named: Strings.Browser.callExpand) {
            observer.expandCall()
        }
        .accessibilityAction(named: observer.micOn ? Strings.Browser.callMuteMic : Strings.Browser.callUnmuteMic) {
            toggleMic()
        }
        .accessibilityAction(named: observer.speakerOn ? Strings.Browser.callSpeakerOff : Strings.Browser.callSpeakerOn) {
            toggleSpeaker()
        }
    }

    // MARK: - Status Indicator

    private func statusDot(size: CGFloat, allowPulse: Bool) -> some View {
        let dotColor: Color = !observer.micOn ? .red : (observer.isConnecting ? .orange : .green)
        let shouldPulse = allowPulse && !reduceMotion && observer.micOn
        return ZStack {
            if shouldPulse {
                Circle()
                    .fill(dotColor.opacity(0.35))
                    .frame(width: size, height: size)
                    .scaleEffect(pulseActive ? 2.0 : 1.0)
                    .opacity(pulseActive ? 0.0 : 0.7)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulseActive)
            } else if !observer.micOn && allowPulse {
                Circle()
                    .fill(Color.red.opacity(0.22))
                    .frame(width: size + 4, height: size + 4)
            }
            Circle()
                .fill(dotColor)
                .frame(width: size, height: size)
        }
        .frame(width: size + 4, height: size + 4)
        .accessibilityHidden(true)
    }

    // MARK: - Gestures & Haptics

    private var expandedDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 0.75 else { return }
                dragOffset = max(-110, min(110, dx * 0.65))
            }
            .onEnded { value in
                let dx = value.translation.width
                let predicted = value.predictedEndTranslation.width
                let dy = value.translation.height
                let isHorizontal = abs(dx) > abs(dy) * 0.75
                if isHorizontal, abs(dx) >= Self.tuckThreshold || abs(predicted) >= Self.tuckVelocityThreshold {
                    let target = edge(forHorizontalDelta: abs(dx) >= Self.tuckThreshold ? dx : predicted)
                    tuck(to: target)
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        dragOffset = 0
                    }
                }
            }
    }

    private func tuckedDragGesture(edge: BrowserCallCapsuleEdge) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let inward = inwardDelta(for: value.translation.width, from: edge)
                guard inward > 0 else { return }
                let sign: CGFloat = (edge == .leading) != (layoutDirection == .rightToLeft) ? 1 : -1
                dragOffset = sign * min(24, inward * 0.45)
            }
            .onEnded { value in
                let inward = inwardDelta(for: value.translation.width, from: edge)
                let predictedInward = inwardDelta(for: value.predictedEndTranslation.width, from: edge)
                if inward >= Self.expandThreshold || predictedInward >= Self.expandVelocityThreshold {
                    expandFromEdge()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        dragOffset = 0
                    }
                }
            }
    }

    private func edge(forHorizontalDelta delta: CGFloat) -> BrowserCallCapsuleEdge {
        let isLeft = delta < 0
        if layoutDirection == .rightToLeft {
            return isLeft ? .trailing : .leading
        }
        return isLeft ? .leading : .trailing
    }

    private func inwardDelta(for delta: CGFloat, from edge: BrowserCallCapsuleEdge) -> CGFloat {
        let expectsPositive = (edge == .leading) != (layoutDirection == .rightToLeft)
        return expectsPositive ? delta : -delta
    }

    private func tuck(to edge: BrowserCallCapsuleEdge) {
        lightHaptic()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            dragOffset = 0
            tuckedEdge = edge
        }
    }

    private func expandFromEdge() {
        lightHaptic()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            dragOffset = 0
            tuckedEdge = nil
        }
    }

    private func toggleMic() {
        lightHaptic()
        observer.toggleMicrophone()
    }

    private func toggleSpeaker() {
        lightHaptic()
        observer.toggleSpeaker()
    }

    private func lightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func startPulseIfNeeded() {
        guard !reduceMotion, observer.hasActiveCall else { return }
        pulseActive = false
        DispatchQueue.main.async {
            pulseActive = true
        }
    }

    private var callAccessibilityValue: String {
        let micState = observer.micOn ? Strings.Browser.callMicLiveStatus : Strings.Browser.callMicMutedStatus
        if observer.callTitle.isEmpty {
            return "\(observer.statusText), \(micState)"
        }
        return "\(observer.callTitle), \(observer.statusText), \(micState)"
    }
}

// MARK: - Call State Observer

/// Bridges `CallCenter.shared` + `CallStore` state into SwiftUI without overwriting `CallStore.onChange`
/// and automatically coordinates `CallCenter.shared.strip(_:shown:)` for the browser overlay.
@MainActor final class BrowserCallCapsuleObserver: ObservableObject {
    @Published private(set) var hasActiveCall = false
    @Published private(set) var micOn = true
    @Published private(set) var micLocked = false
    @Published private(set) var speakerOn = false
    @Published private(set) var statusText = ""
    @Published private(set) var callTitle = ""
    @Published private(set) var isConnecting = false

    private let stripToken = UUID()
    private var stripRegistered = false
    private var isVisible = false
    private weak var observedModel: CallScreenModel?
    private var modelCancellable: AnyCancellable?
    private var notificationCancellables: Set<AnyCancellable> = []
    private var timer: Timer?

    deinit {
        timer?.invalidate()
        let token = stripToken
        Task { @MainActor in
            CallCenter.shared.strip(token, shown: false)
        }
    }

    func start() {
        isVisible = true
        if notificationCancellables.isEmpty {
            NotificationCenter.default.publisher(for: .pairxGroupCallsChanged)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.sync() }
                }
                .store(in: &notificationCancellables)
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.sync() }
                }
                .store(in: &notificationCancellables)
        }
        sync()
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.sync()
                }
            }
        }
    }

    func stop() {
        isVisible = false
        timer?.invalidate()
        timer = nil
        modelCancellable = nil
        observedModel = nil
        notificationCancellables.removeAll()
        setStripShown(false)
    }

    func expandCall() {
        CallCenter.shared.expand()
    }

    func toggleMicrophone() {
        CallCenter.shared.store?.toggleMicrophone()
        sync()
    }

    func toggleSpeaker() {
        CallCenter.shared.store?.toggleSpeaker()
        sync()
    }

    private func sync() {
        let currentModel = CallCenter.shared.currentModel
        if currentModel !== observedModel {
            observedModel = currentModel
            modelCancellable = currentModel?.objectWillChange.sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.sync()
                }
            }
        }

        guard let store = CallCenter.shared.store, !store.phase.ended else {
            if hasActiveCall { hasActiveCall = false }
            if !statusText.isEmpty { statusText = "" }
            if !callTitle.isEmpty { callTitle = "" }
            if isConnecting { isConnecting = false }
            if micLocked { micLocked = false }
            setStripShown(false)
            return
        }

        let newMicOn = store.local.micOn
        let newMicLocked = (!store.maySpeak || store.local.micLocked || store.local.deafened) && !newMicOn
        let newSpeakerOn = store.speakerOn
        let newStatus = store.phase == .active ? CallText.duration(store.elapsed() ?? 0) : store.status()
        let newTitle = store.kind == .party
            ? Strings.Calls.groupCall
            : (store.isGroup && !store.isVoice ? Strings.Group.videoChat : store.title)
        let newConnecting = store.phase != .active

        if !hasActiveCall { hasActiveCall = true }
        if micOn != newMicOn { micOn = newMicOn }
        if micLocked != newMicLocked { micLocked = newMicLocked }
        if speakerOn != newSpeakerOn { speakerOn = newSpeakerOn }
        if statusText != newStatus { statusText = newStatus }
        if callTitle != newTitle { callTitle = newTitle }
        if isConnecting != newConnecting { isConnecting = newConnecting }

        setStripShown(isVisible)
    }

    private func setStripShown(_ shown: Bool) {
        guard stripRegistered != shown else { return }
        stripRegistered = shown
        CallCenter.shared.strip(stripToken, shown: shown)
    }
}

// MARK: - Edge Tab Liquid Glass Shape & Surface

private struct BrowserCallEdgeTabShape: Shape {
    let roundLeft: Bool
    let roundRight: Bool
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, min(rect.width, rect.height) / 2)
        let tl: CGFloat = roundLeft ? r : 0
        let bl: CGFloat = roundLeft ? r : 0
        let tr: CGFloat = roundRight ? r : 0
        let br: CGFloat = roundRight ? r : 0

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        if tr > 0 {
            path.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr),
                        radius: tr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        if br > 0 {
            path.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br),
                        radius: br, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        if bl > 0 {
            path.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl),
                        radius: bl, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        if tl > 0 {
            path.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl),
                        radius: tl, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        }
        path.closeSubpath()
        return path
    }
}

private struct BrowserCallEdgeTabSurface: ViewModifier {
    let edge: BrowserCallCapsuleEdge
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        let onPhysicalLeft = (edge == .leading) != (layoutDirection == .rightToLeft)
        let shape = BrowserCallEdgeTabShape(roundLeft: !onPhysicalLeft, roundRight: onPhysicalLeft, radius: 16)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
        }
    }
}
