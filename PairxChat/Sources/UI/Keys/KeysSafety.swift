import SwiftUI

/// «Код безопасности» on a person's page: 60 digits in 12 groups and the QR, the same on both
/// phones. Scanning the other person's QR checks all of it at once and marks them verified; comparing the digits aloud,
/// «Отметить как проверенный» does. A key that changed since says so until it is checked again.
struct KeysSafetySheet: View {
    @ObservedObject var keys: KeysStore
    let peer: String
    let name: String
    let close: () -> Void
    private enum Load: Equatable { case loading, none, failed(String), ready(KeysStore.Safety) }
    @State private var load = Load.loading
    @State private var scanning = false
    @State private var mismatch = false
    /// The other person's QR was scanned in this sheet: only then may the history be shared —
    /// never by a word that it was compared.
    @State private var scanned = false
    private enum Sharing: Equatable { case idle, busy, done, failed(String) }
    @State private var sharing = Sharing.idle
    /// This phone was not in the chat before the person's key changed: it says where the history can be shared from.
    @State private var elsewhere = false
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        Group {
            if scanning, case .ready(let safety) = load {
                KeysScanView(title: Strings.Keys.safetyScanTitle, hint: Strings.Keys.safetyScanHint(name), found: { text in
                    scanning = false
                    if keys.verify(peer: peer, scanned: text, safety: safety) { scanned = true; Task { await reload() } } else { mismatch = true }
                }, close: { scanning = false })
            } else {
                content
            }
        }
        .task { await reload() }
    }

    private func reload() async {
        guard keys.phase == .confirmed else { load = .failed(Strings.Keys.confirmFirst); return }
        elsewhere = await AppKeys.shared.historyIsElsewhere(with: peer)
        do { load = try await keys.safety(with: peer).map(Load.ready) ?? .none }
        catch { load = .failed(KeysStore.message(error)) }
    }

    @ViewBuilder private var content: some View {
        switch load {
        case .loading:
            AuthStep(title: Strings.Keys.safetyTitle, subtitle: "", back: close, closes: true) {
                ProgressView().frame(maxWidth: .infinity, minHeight: 240)
            } actions: { EmptyView() }
        case .none:
            AuthStep(title: Strings.Keys.safetyTitle, subtitle: Strings.Keys.safetyNoKey(name), back: close, closes: true) { EmptyView() } actions: { EmptyView() }
        case .failed(let message):
            AuthStep(title: Strings.Keys.safetyTitle, subtitle: "", back: close, closes: true) {
                AuthNotice(text: message)
            } actions: {
                if keys.phase == .confirmed { AuthPrimaryButton(title: Strings.Common.retry) { Task { await reload() } } }
            }
        case .ready(let safety): ready(safety)
        }
    }

    private func ready(_ safety: KeysStore.Safety) -> some View {
        let groups = stride(from: 0, to: safety.digits.count, by: 5).map { start -> String in
            let from = safety.digits.index(safety.digits.startIndex, offsetBy: start)
            return String(safety.digits[from..<safety.digits.index(from, offsetBy: 5)])
        }
        return AuthStep(title: Strings.Keys.safetyTitle, subtitle: Strings.Keys.safetyNote(name), back: close, closes: true) {
            state(safety.state)
            AuthQRCard(text: safety.qrText, side: 200)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    Text(group).font(.system(size: 19, weight: .medium, design: .monospaced)).monospacedDigit()
                }
            }
            .padding(.vertical, 16).frame(maxWidth: .infinity)
            .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .ignore).accessibilityLabel(groups.joined(separator: ", "))
            if mismatch { AuthNotice(text: Strings.Keys.safetyMismatch) }
            if AppKeys.shared.hasHistoryToShare(with: peer) { shareHistory }
        } actions: {
            AuthPrimaryButton(title: Strings.Keys.safetyScan) { mismatch = false; scanning = true }
            if safety.state == .verified {
                AuthSecondaryButton(title: Strings.Keys.safetyUnmark) { keys.clearVerified(peer: peer); Task { await reload() } }
            } else {
                AuthSecondaryButton(title: Strings.Keys.safetyMark) { keys.markVerified(peer: peer, key: safety.theirKey); Task { await reload() } }
            }
        }
    }

    /// «Поделиться историей»: the person's key changed and what was written before it is closed to their new devices.
    @ViewBuilder private var shareHistory: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                sharing = .busy
                Task {
                    do { try await AppKeys.shared.shareHistory(with: peer); sharing = .done }
                    catch { sharing = .failed((error as? ChatError)?.message ?? KeysStore.message(error)) }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: sharing == .done ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                    Text(Strings.Keys.shareHistory).fontWeight(.medium)
                    Spacer(minLength: 0)
                    if sharing == .busy { ProgressView() }
                }
                .padding(.horizontal, 16).frame(minHeight: 50)
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundStyle(scanned && !elsewhere && sharing != .done ? Color(uiColor: .pairxAccent) : muted)
            .disabled(!scanned || elsewhere || sharing == .busy || sharing == .done)
            Text(elsewhere ? Strings.Keys.shareHistoryElsewhere : Strings.Keys.shareHistoryNote).font(.footnote).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            if case .failed(let message) = sharing { AuthNotice(text: message) }
        }
    }

    @ViewBuilder private func state(_ state: KeysStore.Verification) -> some View {
        switch state {
        case .verified:
            Label(Strings.Keys.safetyVerified, systemImage: "checkmark.seal.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.green)
        case .changed:
            Label(Strings.Keys.safetyChanged(name), systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .unverified:
            EmptyView()
        }
    }
}
