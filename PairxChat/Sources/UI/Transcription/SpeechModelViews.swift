import SwiftUI
import UIKit

/// The offer at the first voice message transcribed: fetch the enhanced model, or keep the phone's
/// own recognition. Either way this message is transcribed at once, by the phone's recognition while the model loads.
struct SpeechModelOfferSheet: View {
    let size: Int64
    let answer: (SpeechModelChoice) -> Void
    @State private var askCellular = false
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Color(uiColor: .pairxAccent))
                .frame(width: 72, height: 72)
                .background(Circle().fill(Color(uiColor: .pairxAccent).opacity(0.14)))
                .padding(.top, 28)
                .accessibilityHidden(true)
            Text(Strings.SpeechModel.title)
                .font(.title2.bold()).multilineTextAlignment(.center)
                .padding(.top, 16)
            Text(Strings.SpeechModel.offerText)
                .font(.body).foregroundStyle(muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Spacer(minLength: 24)
            Button {
                if SpeechModelCenter.shared.onCellular { askCellular = true } else { answer(.enhanced) }
            } label: {
                Text(Strings.SpeechModel.downloadSize(StorageModel.text(size))).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .foregroundStyle(Color.friendsOnAccentFill)
            .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
            .tint(Color(uiColor: .pairxAccentFill))
            Button { answer(.builtIn) } label: {
                Text(Strings.SpeechModel.useBuiltIn).font(.body.weight(.medium)).frame(maxWidth: .infinity)
            }
            .controlSize(.large).padding(.top, 6)
            Text(Strings.SpeechModel.offerNote)
                .font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10).padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
        .pairxTint()
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
        .alert(Strings.SpeechModel.cellularTitle, isPresented: $askCellular) {
            Button(Strings.SpeechModel.download) { answer(.enhanced) }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { Text(Strings.SpeechModel.cellularText(StorageModel.text(size))) }
    }
}

/// «Хранилище → Расшифровка»: the model's state with the one thing to do about it — fetch, stop, or remove.
struct SpeechModelSection: View {
    @ObservedObject private var center = SpeechModelCenter.shared
    @State private var askCellular = false
    @State private var askRemove = false
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        if center.supported {
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Strings.SpeechModel.title)
                        Text(status).font(.footnote).foregroundStyle(muted).monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    trailing
                }
                .accessibilityElement(children: .combine)
                if case .downloading(let done) = center.state {
                    ProgressView(value: Double(done), total: Double(max(center.size, 1)))
                        .accessibilityHidden(true)
                }
                if center.state == .ready {
                    Button(Strings.SpeechModel.remove, role: .destructive) { askRemove = true }
                }
            } header: { Text(Strings.SpeechModel.section) } footer: { Text(footer) }
            .alert(Strings.SpeechModel.cellularTitle, isPresented: $askCellular) {
                Button(Strings.SpeechModel.download) { center.download() }
                Button(Strings.Common.cancel, role: .cancel) {}
            } message: { Text(Strings.SpeechModel.cellularText(StorageModel.text(center.size))) }
            .confirmationDialog(Strings.SpeechModel.removeQuestion, isPresented: $askRemove, titleVisibility: .visible) {
                Button(Strings.SpeechModel.removeSize(StorageModel.text(center.size)), role: .destructive) { center.remove() }
                Button(Strings.Common.cancel, role: .cancel) {}
            } message: { Text(Strings.SpeechModel.removeNote) }
        }
    }

    private var status: String {
        switch center.state {
        case .absent, .failed:
            let fetched = center.fetched
            return fetched > 0 ? Strings.SpeechModel.paused(StorageModel.text(fetched), StorageModel.text(center.size)) : Strings.SpeechModel.notDownloaded
        case .downloading(let done): return Strings.SpeechModel.progress(StorageModel.text(done), StorageModel.text(center.size))
        case .preparing: return Strings.SpeechModel.preparing
        case .ready: return Strings.SpeechModel.ready(StorageModel.text(center.size))
        }
    }

    @ViewBuilder private var trailing: some View {
        switch center.state {
        case .absent, .failed:
            Button(center.fetched > 0 ? Strings.SpeechModel.resume : Strings.SpeechModel.download) {
                if center.onCellular { askCellular = true } else { center.download() }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
        case .downloading:
            Button(Strings.Common.cancel) { center.cancel() }.buttonStyle(.borderless)
        case .preparing:
            ProgressView()
        case .ready:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
        }
    }

    private var footer: String {
        if case .failed(let failure) = center.state { return failure.message + "\n\n" + Strings.SpeechModel.footer }
        return Strings.SpeechModel.footer
    }
}
