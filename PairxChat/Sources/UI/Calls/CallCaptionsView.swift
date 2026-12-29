import SwiftUI
import Translation

/// The captions over a call: the last phrases on glass, who says them, and a system menu for the language. Older phrases scroll back.
struct CallCaptionsView: View {
    @ObservedObject var model: CallCaptionsModel
    /// About three lines and a name, larger with the text; on the largest text it scrolls inside this rather than cover the call.
    @ScaledMetric(relativeTo: .body) private var room: CGFloat = 92
    @State private var height: CGFloat = 0

    var body: some View {
        if #available(iOS 26.0, *) {
            if model.on { panel } else if let note = model.note { word(note) }
        }
    }

    @available(iOS 26.0, *) private var panel: some View {
        HStack(alignment: .top, spacing: 4) {
            Group {
                if let note = model.note { quiet(note) }
                else if case .loading(let part) = model.phase { loading(part) }
                else if model.captions.isEmpty { quiet(Strings.Calls.captionsWaiting) }
                else { phrases }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            menu
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .onAppear { model.appeared() }
        .onDisappear { model.disappeared() }
        .transition(.opacity)
    }

    @available(iOS 26.0, *) private var phrases: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(model.captions.enumerated()), id: \.element.id) { index, caption in
                    let name = model.name(caption.speaker)
                    let first = index == 0 || model.captions[index - 1].speaker != caption.speaker
                    VStack(alignment: .leading, spacing: 0) {
                        if first, !name.isEmpty {
                            Text(name).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).accessibilityHidden(true)
                        }
                        Text(caption.translation ?? caption.text).font(.body.weight(.medium)).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(name.isEmpty ? (caption.translation ?? caption.text) : "\(name): \(caption.translation ?? caption.text)")
                    .accessibilityAddTraits(caption.open ? .updatesFrequently : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(height: shownHeight)
        // Older lines fade under the panel's top instead of being cut in half; nothing fades while all of them fit.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(height > shownHeight ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
                Color.black
            }
        }
    }

    private var shownHeight: CGFloat { min(max(height, 44), min(room, 220)) }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
    }

    private func loading(_ part: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            quiet(Strings.Calls.captionsLoading)
            if let part, part > 0 { ProgressView(value: min(part, 1)).tint(.white) } else { ProgressView().tint(.white) }
        }
        .accessibilityElement(children: .combine)
    }

    @available(iOS 26.0, *) private func word(_ note: String) -> some View {
        Text(note).font(.footnote).foregroundStyle(.white.opacity(0.9)).multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10).glassEffect(.regular, in: .capsule).transition(.opacity)
    }

    private var menu: some View {
        Menu {
            if model.translationOffered {
                Toggle(isOn: Binding(get: { model.translating }, set: { model.setTranslating($0) })) {
                    Label(Strings.Calls.captionsTranslate(CallCaptionsModel.name(model.target)), systemImage: "translate")
                }.toggleStyle(.automatic) // the menu's own ✓: see PairxSwitchStyle
            }
            Menu {
                picker(model.near)
                if !model.others.isEmpty { Menu(Strings.Calls.captionsLanguagesOther) { picker(model.others) } }
            } label: {
                Label(Strings.Calls.captionsLanguage, systemImage: "globe")
                Text(CallCaptionsModel.name(model.language))
            }
            Divider()
            CallCaptionsButton(model: model)
        } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.white).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Strings.Calls.captionsOptions)
    }

    private func picker(_ languages: [String]) -> some View {
        Picker(Strings.Calls.captionsLanguage, selection: Binding(get: { model.language }, set: { model.choose($0) })) {
            ForEach(languages, id: \.self) { Text(CallCaptionsModel.name($0)).tag($0) }
        }
        .pickerStyle(.inline).labelsHidden()
    }
}

/// «Субтитры» for a call's menu; nothing where the phone does not recognise speech.
struct CallCaptionsButton: View {
    @ObservedObject var model: CallCaptionsModel
    var body: some View {
        if model.available {
            Button { model.toggle() } label: {
                Label(model.on ? Strings.Calls.captionsOff : Strings.Calls.captions, systemImage: "captions.bubble")
            }
        }
    }
}

extension View {
    /// What captions ask on the call's screen: the question before they start, and the system's own sheet for a translation's languages.
    func callCaptions(_ model: CallCaptionsModel) -> some View { modifier(CallCaptionsQuestions(model: model)) }
}

private struct CallCaptionsQuestions: ViewModifier {
    @ObservedObject var model: CallCaptionsModel
    func body(content: Content) -> some View {
        let asked = content
            .alert(Strings.Calls.captions, isPresented: Binding(get: { model.question != nil }, set: { if !$0 { model.question = nil } }), presenting: model.question) { question in
                Button(Strings.Common.cancel, role: .cancel) {}
                Button(Strings.Calls.captionsOn) { model.confirm(question) }
            } message: { Text($0.text) }
        if #available(iOS 26.0, *) { asked.modifier(CallCaptionsLanguages(model: model)) } else { asked }
    }
}

@available(iOS 26.0, *)
private struct CallCaptionsLanguages: ViewModifier {
    @ObservedObject var model: CallCaptionsModel
    @State private var configuration: TranslationSession.Configuration?
    func body(content: Content) -> some View {
        content
            .onChange(of: model.translationRequest) { _, request in
                guard request != nil else { configuration = nil; return }
                configuration = CallCaptionTranslation.configuration(from: model.language, to: model.target)
            }
            .translationTask(configuration) { session in
                do {
                    try await session.prepareTranslation()
                    model.translationReady()
                } catch is CancellationError {
                    model.translationReady()
                } catch { model.translationFailed() }
            }
    }
}
