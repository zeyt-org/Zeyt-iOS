import SwiftUI

/// Turning «Файлы» on: step screens as the keys' own, one decision a
/// step. A person with a recovery code may have «Файлы» on another device: this iPhone turns on without the code and
/// waits to be let in, «Ввести код восстановления» the second way on the same screen; the iPhone that made the storage is
/// asked for the code then (FilesBegin). A person without a code has no «Файлы» yet: the code is made, shown and written
/// down first. The same steps and words as the Mac's and Android's.
struct FilesSetupSheet: View {
    @ObservedObject var model: FilesPresentation
    @ObservedObject var keys: KeysStore
    /// «Включить снова» of a removed device: straight to turning on, as a new device, without «Что это».
    var again = false
    let close: () -> Void
    /// «Открыть «Файлы»» on the last step.
    let opened: () -> Void
    private enum Page: Equatable { case intro, code, create(String), turning, ready, waiting }
    @State private var page = Page.intro
    @State private var notice: String?
    /// The code's step came from the waiting one: back goes there, and the code lets this iPhone in.
    @State private var fromWaiting = false
    @State private var started = false

    private var confirmed: Bool { model.store.preview || keys.filesIdentity != nil }
    private var hasCode: Bool { keys.backup?.exists == true }
    /// On here and the storage made here: only the code is owed.
    private var owed: Bool { model.store.codeOwed }

    var body: some View {
        Group {
            switch page {
            case .intro: intro
            case .code: if hasCode { enter } else { make }
            case .create(let code):
                KeysRecoveryCodePages(keys: keys, code: code, back: { page = .code }) { await keys.saveRecoveryCode($0) } done: { turnOn(code) }
            case .turning:
                AuthStep(title: Strings.Files.turningOn, subtitle: Strings.Files.turningOnNote, busy: true) {
                    FilesRing(side: 36).frame(maxWidth: .infinity).padding(.top, 48)
                } actions: { EmptyView() }
            case .ready: ready
            case .waiting: waiting
            }
        }
        .background(FilesLook.background.ignoresSafeArea())
        .interactiveDismissDisabled(page == .turning || { if case .create = page { return true }; return false }())
        .onChange(of: page) { _ in keys.clearNotice() }
        .onAppear {
            guard !started else { return }
            started = true
            // An iPhone closed on the code's step is asked for it again; «Включить снова» begins at once.
            if owed { page = .code } else if again, confirmed { start() }
        }
    }

    private var intro: some View {
        AuthStep(title: Strings.Files.setupTitle, subtitle: Strings.Files.setupNote, back: close, closes: true) {
            // The set's folder in the text's colour, as every icon of «Файлы».
            FilesLook.image("type-folder").resizable().scaledToFit()
            .foregroundStyle(FilesLook.text).frame(width: 72, height: 72)
                .frame(maxWidth: .infinity).padding(.vertical, 24).accessibilityHidden(true)
            FilesText(Strings.Files.setupWarning).font(.callout.weight(.semibold)).foregroundStyle(FilesLook.text).fixedSize(horizontal: false, vertical: true)
            if !confirmed { AuthNotice(text: Strings.Files.needsConfirmed) } else { AuthNotice(text: notice ?? "") }
        } actions: {
            if confirmed {
                AuthPrimaryButton(title: Strings.Common.continue) { start() }
            } else {
                // Confirmed once, for the chats and the files alike: «Подтвердите этот iPhone» comes over the app once this
                // sheet is gone, and «Продолжить» here is enough after it.
                AuthPrimaryButton(title: Strings.Keys.confirmThisDevice) {
                    close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        ScreenFront.tap { NotificationCenter.default.post(name: .zeytConfirmDevice, object: nil) }
                    }
                }
            }
        }
    }

    /// «Продолжить»: with a code, on without it (FilesBegin); without one, the code is made first.
    private func start() {
        notice = nil
        guard hasCode || model.store.preview else { page = .code; return }
        page = .turning
        Task { answer(await model.store.begin(), withoutCode: true) }
    }

    /// The person has a code: given back as everywhere (KeysCodeEntry) and checked against the account's copy before
    /// anything turns on.
    private var enter: some View {
        KeysCodeEntry(title: Strings.Files.codeTitle, subtitle: fromWaiting ? Strings.RecoveryCode.enterNote : Strings.RecoveryCode.filesNote,
                      action: Strings.Common.continue, back: codeBack, closes: owed && !fromWaiting, busy: keys.busy, notice: notice ?? keys.notice,
                      passwords: KeysPasswords.of(demo: model.store.preview), clear: { notice = nil; keys.clearNotice() }) { code in
            if !model.store.preview { guard await keys.checkRecoveryCode(code) else { return } }
            turnOn(code)
        }
    }

    /// Back from the code: to the waiting step it came from; closing when only the code is owed; else to the start.
    private var codeBack: () -> Void {
        if fromWaiting { return { fromWaiting = false; notice = nil; page = .waiting } }
        if owed { return close }
        return { notice = nil; page = .intro }
    }

    /// No code yet: made here, as in «Код восстановления», and it protects the chats too.
    private var make: some View {
        AuthStep(title: Strings.Files.codeNeededTitle, subtitle: Strings.Files.codeNeededNote, back: { page = .intro }, busy: keys.busy) {
            Image(systemName: "key.horizontal.fill").font(.system(size: 64, weight: .light)).foregroundStyle(FilesLook.text)
                .frame(maxWidth: .infinity).padding(.vertical, 24).accessibilityHidden(true)
            AuthNotice(text: notice ?? keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Keys.recoveryCreate, busy: keys.busy) {
                Task {
                    guard await keys.prepareRecoveryChange(), let code = keys.newRecoveryCode() else { return }
                    page = .create(code)
                }
            }
        }
    }

    private var ready: some View {
        AuthStep(title: Strings.Files.readyTitle, subtitle: Strings.Files.readyNote) {
            // Plays once (the scene does not loop).
            PairxAnimationImage(animation: .success).frame(width: PairxAnimation.side, height: PairxAnimation.side)
                .frame(maxWidth: .infinity).padding(.top, 8).accessibilityHidden(true)
            FilesText(Strings.Files.inFilesApp).font(.subheadline).foregroundStyle(FilesLook.muted).frame(maxWidth: .infinity).multilineTextAlignment(.center)
        } actions: {
            AuthPrimaryButton(title: Strings.Files.openFiles) { opened() }
        }
    }

    /// Waits to be let in by another device; the recovery code is the second way.
    private var waiting: some View {
        AuthStep(title: Strings.Files.waitingTitle, subtitle: Strings.Files.waitingOrCode) {
            PairxAnimationImage(animation: .devices).frame(width: PairxAnimation.side, height: PairxAnimation.side)
                .frame(maxWidth: .infinity).padding(.top, 8).accessibilityHidden(true)
            AuthNotice(text: notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done) { opened() }
            AuthLink(title: Strings.Files.enterCode) { notice = nil; fromWaiting = true; page = .code }
        }
    }

    private func turnOn(_ code: String) {
        page = .turning
        Task { answer(await model.store.enable(code: code)) }
    }

    /// What turning on came to. `withoutCode`: from «Продолжить» (FilesBegin), no code typed — a failure goes back there.
    private func answer(_ result: FilesEnableResult, withoutCode: Bool = false) {
        switch result {
        case .ready: notice = nil; page = .ready
        // Waiting still: by the code too, when the storage has no copy for it yet.
        case .waiting: notice = fromWaiting ? Strings.Files.codeNoCopy : nil; fromWaiting = false; page = .waiting
        // This iPhone made the person's storage: the code seals their key for it.
        case .first: notice = nil; page = .code
        // Not allowed in the Files app yet: the overview says how (FilesPhase.hidden).
        case .hidden: opened()
        case .wrongCode: notice = Strings.Files.codeOther; page = .code
        case .tooMany: notice = Strings.Files.codeTooMany; page = .code
        // The code's step got no answer in time: it may have gone through. Said, never asked again by itself; the
        // overview behind shows what the phase is now.
        case .unanswered: notice = Strings.Files.unanswered; page = .code
        case .failed:
            notice = FilesSetup.shared.problem ?? (withoutCode ? Strings.Files.failed : Strings.Files.codeFailed)
            page = withoutCode ? .intro : .code
        }
    }
}

/// An iPhone that waits to be let in: another device with «Файлы» lets it in by itself, or the code does.
struct FilesCodeSheet: View {
    @ObservedObject var model: FilesPresentation
    @Environment(\.dismiss) private var dismiss
    @State private var notice: String?
    @State private var busy = false
    @State private var joined = false

    var body: some View {
        Group {
            if joined {
                AuthStep(title: Strings.Files.joinedTitle, subtitle: Strings.Files.inFilesApp) {
                    // «Готово» plays once, as the step `ready` of turning on.
                    PairxAnimationImage(animation: .success).frame(width: PairxAnimation.side, height: PairxAnimation.side)
                        .frame(maxWidth: .infinity).padding(.top, 8).accessibilityHidden(true)
                } actions: { AuthPrimaryButton(title: Strings.Common.done) { dismiss() } }
            } else {
                KeysCodeEntry(title: Strings.Files.codeTitle, action: Strings.Common.continue, back: { dismiss() }, closes: true, busy: busy, notice: notice,
                              passwords: KeysPasswords.of(demo: model.store.preview), clear: { notice = nil }) { code in await enter(code) }
            }
        }
        .background(FilesLook.background.ignoresSafeArea())
        .interactiveDismissDisabled(busy)
    }

    private func enter(_ code: String) async {
        busy = true; notice = nil
        defer { busy = false }
        switch await model.store.enterCode(code) {
        case .ready, .first: joined = true
        case .wrongCode: notice = Strings.Files.codeWrong
        case .hidden: notice = Strings.Files.codeFailed
        case .tooMany: notice = Strings.Files.codeTooMany
        case .waiting: notice = Strings.Files.codeNoCopy
        case .unanswered: notice = Strings.Files.unanswered
        case .failed: notice = Strings.Files.codeFailed
        }
    }
}

/// The row atop the profile (for both phones): «Файлы» and their state in one line; shown only once the
/// server has the storage, or while «Файлы» are on here.
struct FilesProfileRow: View {
    @ObservedObject var model: FilesPresentation
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        if model.store.offered || model.store.isOn {
            ProfileGroup {
                if typeSize.isAccessibilitySize, !value.isEmpty { stacked }
                else {
                    ProfileRow(icon: "folder", tint: Color(uiColor: .pairxAccent), title: Strings.Files.title, value: value,
                               badge: model.store.attention, plain: true, action: open)
                        .accessibilityValue(model.lineText)
                }
            }
            .onAppear { model.peek() }
        }
    }
    /// At the largest sizes the state goes under «Файлы», as the system's Settings do, instead of shrinking to «…».
    private var stacked: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                PairxGlyph.image("folder", size: 19, weight: .regular).foregroundStyle(Color(uiColor: .pairxAccent))
                    .frame(width: 30, height: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    FilesText(Strings.Files.title).font(.body).foregroundStyle(FilesLook.text)
                    // Large, but never broken into syllables («Сохра-няется»).
                    Text(value).font(.subheadline).foregroundStyle(FilesLook.muted).dynamicTypeSize(...DynamicTypeSize.accessibility2)
                }
                Spacer(minLength: 8)
                if model.store.attention > 0 {
                    Text("\(min(model.store.attention, 99))").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(minWidth: 24, minHeight: 24).background(.red, in: Capsule()).accessibilityHidden(true)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(FilesLook.muted.opacity(0.6))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine).accessibilityValue(model.lineText)
    }
    /// Short enough for the row: the full line is on the overview.
    private var value: String {
        switch model.store.shownLine {
        case .off: return Strings.Files.turnOn
        case .hidden: return Strings.Files.hiddenRow
        case .saving(let n): return Strings.Files.saving(n)
        case .saved: return ""
        default: return model.lineText
        }
    }
}
