import SwiftUI
import UIKit

/// «Импорт по ссылке»: a link to a Telegram set is pasted, the sheet says what
/// it holds, and the import runs on the server — the sheet shows how far it is and may be closed meanwhile. The words on
/// screen name no other messenger: only the finished set says where it came from.
struct StickerImportSheet: View {
    @ObservedObject var library: StickerLibraryStore
    /// An import already running, to follow instead of asking for a link.
    let resume: StickerImport?
    /// The set an import made, to open after the sheet goes.
    let open: (String) -> Void
    let close: () -> Void

    private enum Step: Equatable {
        case link
        case preview(StickerImportPreview)
        case running(StickerImport)
        case finished(StickerImport)
        case failed(String)
    }

    @State private var step: Step = .link
    @State private var link = ""
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var background: Color { Color(uiColor: .appBackground) }

    var body: some View {
        NavigationStack {
            ScrollView { content.padding(.horizontal, StickerStyle.gutter).padding(.top, 8).padding(.bottom, 24) }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom) { bottom }
                .background(background.ignoresSafeArea())
                .navigationTitle(Strings.Sticker.importTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { close() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)) }.accessibilityLabel(Strings.Common.close)
                    }
                }
        }
        .presentationBackground(background)
        .onAppear {
            if let resume { step = resume.running ? .running(resume) : .finished(resume) } else { focused = true }
        }
        .task(id: runningID) { await follow() }
        .alert(Strings.Space.failed, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .link: linkStep
        case .preview(let preview): previewStep(preview)
        case .running(let state): progressStep(state)
        case .finished(let state): finishedStep(state)
        case .failed(let message): failedStep(message)
        }
    }

    private var linkStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Strings.Sticker.importPrompt).font(.headline)
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(muted)
                TextField(Strings.Sticker.importPlaceholder, text: $link)
                    .keyboardType(.URL).textContentType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.next).onSubmit(check)
                    .focused($focused)
                if link.isEmpty {
                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in if let text = strings.first { link = text.trimmingCharacters(in: .whitespacesAndNewlines) } }
                    }
                    .labelStyle(.iconOnly).buttonBorderShape(.capsule).controlSize(.small)
                } else {
                    Button { link = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(muted) }
                        .buttonStyle(.plain).accessibilityLabel(Strings.Common.clear)
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 50)
            .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(Strings.Sticker.importNote).font(.footnote).foregroundStyle(muted)
        }
    }

    private func previewStep(_ preview: StickerImportPreview) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.down.right.fill")
                .font(.system(size: 44)).foregroundStyle(Color.friendsAccentFill).padding(.top, 12).padding(.bottom, 4)
                .accessibilityHidden(true)
            Text(preview.title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
            Text(Strings.Sticker.count(preview.importable) + " · " + Strings.Sticker.fromTelegram).font(.subheadline).foregroundStyle(muted)
            if preview.animated > 0 {
                Text(Strings.Sticker.importAnimated(preview.animated)).font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center).padding(.top, 4)
            }
            Text(Strings.Sticker.importNote).font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private func progressStep(_ state: StickerImport) -> some View {
        VStack(spacing: 12) {
            Text(state.title).font(.title3.weight(.bold)).multilineTextAlignment(.center).padding(.top, 16)
            ProgressView(value: state.fraction).tint(Color.friendsAccentFill).padding(.horizontal, 8)
                .animation(.easeOut(duration: 0.3), value: state.done)
            // A share, not «N of M»: the total also counts stickers the set will not get.
            Text(state.fraction, format: .percent.precision(.fractionLength(0))).font(.subheadline.monospacedDigit()).foregroundStyle(muted)
            Text(Strings.Sticker.importProgressNote).font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center).padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func finishedStep(_ state: StickerImport) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(Color.friendsAccentFill).padding(.top, 12)
                .accessibilityHidden(true)
            Text(Strings.Sticker.importDone).font(.title3.weight(.bold))
            Text(state.set?.title ?? state.title).font(.body).multilineTextAlignment(.center)
            if let set = state.set { Text(Strings.Sticker.count(set.stickers.count)).font(.subheadline).foregroundStyle(muted) }
            if state.skipped > 0 {
                Text(Strings.Sticker.importSkipped(state.skipped)).font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func failedStep(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(muted).padding(.top, 12)
                .accessibilityHidden(true)
            Text(Strings.Space.failed).font(.title3.weight(.bold))
            Text(message).font(.subheadline).foregroundStyle(muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var bottom: some View {
        Group {
            switch step {
            case .link:
                StickerPrimaryButton(title: Strings.Sticker.next, busy: busy, action: check)
                    .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            case .preview(let preview):
                VStack(spacing: 8) {
                    StickerPrimaryButton(title: Strings.Sticker.importStart(preview.importable), symbol: "square.and.arrow.down", busy: busy) { start() }
                    StickerSecondaryButton(title: Strings.Common.back) { step = .link }
                }
            case .running:
                StickerSecondaryButton(title: Strings.Common.close, action: close)
            case .finished(let state):
                if let set = state.set {
                    StickerPrimaryButton(title: Strings.Sticker.importOpen) { close(); open(set.set) }
                } else {
                    StickerSecondaryButton(title: Strings.Common.close, action: close)
                }
            case .failed:
                StickerPrimaryButton(title: Strings.Sticker.importRetry) { step = .link; focused = true }
            }
        }
        .padding(.horizontal, StickerStyle.gutter).padding(.top, 10).padding(.bottom, 8)
        .background(background.ignoresSafeArea())
    }

    // MARK: Actions

    private var runningID: String? { if case .running(let state) = step { return state.id }; return nil }

    private func check() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        busy = true
        Task {
            do { step = .preview(try await library.importPreview(text)) } catch { problem = message(error) }
            busy = false
        }
    }

    private func start() {
        guard !busy else { return }
        busy = true
        Task {
            do {
                let state = try await library.importStart(link.trimmingCharacters(in: .whitespacesAndNewlines))
                step = state.running ? .running(state) : state.failed ? .failed(state.message ?? Strings.Common.tryAgain) : .finished(state)
            } catch { problem = message(error) }
            busy = false
        }
    }

    /// While an import runs: its state every second, until it is done or the sheet goes.
    private func follow() async {
        guard let id = runningID else { return }
        var misses = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            do {
                // The server knows of no such import any more: nothing to wait for.
                guard let state = try await library.importStatus(id) else { step = .failed(Strings.Common.tryAgain); return }
                misses = 0
                if state.running {
                    step = .running(state)
                } else {
                    if state.finished { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                    step = state.failed ? .failed(state.message ?? Strings.Common.tryAgain) : .finished(state)
                    return
                }
            } catch {
                // A dropped connection: the import goes on on the server; the sheet keeps asking a little slower.
                misses += 1
                try? await Task.sleep(nanoseconds: UInt64(min(misses, 5)) * 1_000_000_000)
            }
        }
    }

    private func message(_ error: Error) -> String { (error as? ChatError)?.message ?? Strings.Common.tryAgain }
}
