import SwiftUI
import UIKit

/// The glass of the message menu from iOS 26, moving as Messages' (recorded frame by frame at 60 fps): the
/// panel of actions grows out of the bubble's edge, and ~0.17 s later a drop at the bubble's far upper corner rises and
/// spreads into the capsule of reactions. On the way back the panel folds into the bubble first, the capsule gathers
/// into its drop after it. The glass and its springs are the system's (`glassEffect`).
/// The rows are the menu's own views, inside the glass; the emoji stand over the capsule, in the menu's view, as they
/// rise above it under a finger.
@available(iOS 26.0, *)
@MainActor
final class MessageMenuGlass {
    static let corner: CGFloat = 33
    /// How long after the panel the reactions start, and how long the whole way back takes.
    static let barDelay: TimeInterval = 0.15
    static let closing: TimeInterval = 0.32

    let model: MessageMenuGlassModel
    private let host: UIHostingController<MessageMenuGlassView>
    var view: UIView { host.view }

    init(rows: UIView, panel: CGRect, bar: CGRect, bubble: CGRect, outgoing: Bool, in bounds: CGRect) {
        model = MessageMenuGlassModel(rows: rows, panel: panel, bar: bar, bubble: bubble, outgoing: outgoing)
        host = UIHostingController(rootView: MessageMenuGlassView(model: model))
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.frame = bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    func open() {
        guard !model.still else {
            withAnimation(.easeInOut(duration: 0.2)) { model.panelShown = true; model.stage = .open }
            return
        }
        withAnimation(.spring(duration: 0.28, bounce: 0.06)) { model.panelShown = true }
        withAnimation(.spring(duration: 0.18, bounce: 0).delay(Self.barDelay)) { model.stage = .drop }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.barDelay + 0.06) { [model] in
            guard model.panelShown else { return }
            withAnimation(.spring(duration: 0.34, bounce: 0.12)) { model.stage = .open }
        }
    }

    func close() {
        guard !model.still else {
            withAnimation(.easeInOut(duration: 0.2)) { model.panelShown = false; model.stage = .hidden }
            return
        }
        withAnimation(.spring(duration: 0.2, bounce: 0)) { model.panelShown = false }
        withAnimation(.spring(duration: 0.24, bounce: 0)) { model.stage = .drop }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [model] in
            withAnimation(.easeOut(duration: 0.14)) { model.stage = .hidden }
        }
    }

    /// Other rows (words selected in the bubble, or none again): the panel takes their size, its rows dissolve.
    func replace(rows: UIView, panel: CGRect, animated: Bool) {
        withAnimation(animated ? .spring(duration: 0.28, bounce: 0) : nil) {
            model.rows = rows
            model.panel = panel
        }
    }
}

@available(iOS 26.0, *)
@MainActor
final class MessageMenuGlassModel: ObservableObject {
    enum Stage { case hidden, drop, open }

    @Published var rows: UIView
    @Published var panel: CGRect
    @Published var panelShown = false
    @Published var stage = Stage.hidden
    let bar: CGRect
    let bubble: CGRect
    let outgoing: Bool
    /// Reduce Motion: both panels only fade, in their places.
    let still = UIAccessibility.isReduceMotionEnabled
    private var folded: Bool { !panelShown && !still }
    var panelScale: CGFloat { folded ? 0.42 : 1 }
    var panelRise: CGFloat { folded ? 18 : 0 }

    init(rows: UIView, panel: CGRect, bar: CGRect, bubble: CGRect, outgoing: Bool) {
        self.rows = rows
        self.panel = panel
        self.bar = bar
        self.bubble = bubble
        self.outgoing = outgoing
    }

    /// The capsule's glass now: nothing much at the bubble's corner, the drop risen off it, the whole bar.
    var barShape: CGRect {
        if still { return bar }
        // The bubble's corner away from its own side; a wide bubble's is kept within the bar.
        let edge = min(max(outgoing ? bubble.minX : bubble.maxX, bar.minX + 22), bar.maxX - 22)
        switch stage {
        case .hidden: return CGRect(x: edge - 7, y: bubble.minY - 3, width: 14, height: 14)
        case .drop: return CGRect(x: edge - 18, y: bar.midY - 14, width: 36, height: 36)
        case .open: return bar
        }
    }
}

@available(iOS 26.0, *)
struct MessageMenuGlassView: View {
    @ObservedObject var model: MessageMenuGlassModel
    @Environment(\.colorScheme) private var scheme

    /// Dense, as the «+» panel's and Messages': words must read over any chat, which is not blurred under them.
    private var glass: Glass {
        .regular.tint(scheme == .dark ? Color(white: 0.12).opacity(0.88) : Color.white.opacity(0.72)).interactive()
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            // Two pieces of glass, each no larger than itself: one container round both had the phone blur the whole
            // screen on every frame.
            panel
            // None where I may not react.
            if !model.bar.isEmpty { bar }
        }
        .ignoresSafeArea()
    }

    private var panel: some View {
        MessageMenuRows(rows: model.rows)
            .id(ObjectIdentifier(model.rows))
            .transition(.opacity)
            .frame(width: model.panel.width, height: model.panel.height)
            .glassEffect(glass, in: .rect(cornerRadius: MessageMenuGlass.corner))
            .scaleEffect(model.panelScale, anchor: model.outgoing ? .topTrailing : .topLeading)
            .opacity(model.panelShown ? 1 : 0)
            // From behind the bubble's edge.
            .offset(x: model.panel.minX, y: model.panel.minY - model.panelRise)
    }

    private var bar: some View {
        let shape = model.barShape
        return Color.clear
            .frame(width: shape.width, height: shape.height)
            .glassEffect(glass, in: .capsule)
            .opacity(model.stage == .hidden ? 0 : 1)
            .offset(x: shape.minX, y: shape.minY)
            .allowsHitTesting(false)
    }
}

/// The menu's rows, a UIKit view made by the menu, at the panel's size.
@available(iOS 26.0, *)
private struct MessageMenuRows: UIViewRepresentable {
    let rows: UIView
    func makeUIView(context: Context) -> UIView { rows }
    func updateUIView(_ view: UIView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: uiView.bounds.size)
    }
}
