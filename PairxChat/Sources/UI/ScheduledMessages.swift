import SwiftUI

/// Follows the store for the sheet of scheduled messages: the host tells it of every change, as it does the pinned list.
@MainActor final class ScheduledMessagesModel: ObservableObject {
    func storeChanged() { objectWillChange.send() }
}

/// «Отложенные сообщения» of the open chat (in «Избранное» — «Напоминания»): mine waiting, the first to go
/// first, each with its time; a tap offers «Отправить сейчас», «Изменить время» and «Удалить». One that could not go says
/// why. Port of ScheduledPage.kt.
struct ScheduledMessagesSheet: View {
    let session: ChatSession
    let conversation: String
    let saved: Bool
    @ObservedObject var model: ScheduledMessagesModel
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: ScheduledMessage?
    @State private var deleting: ScheduledMessage?
    @State private var moving: ScheduledMessage?
    /// What the chat's status line said before the last change here: anything new is why that change failed. The line itself
    /// is under this sheet.
    @State private var before: String?

    private var store: ChatStore { session.store }

    var body: some View {
        NavigationStack {
            List {
                if let before, !store.error.isEmpty, store.error != before { Section { Text(store.error).foregroundStyle(.red) } }
                content
            }
            .navigationTitle(saved ? Strings.Scheduled.reminders : Strings.Scheduled.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
            .confirmationDialog("", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), presenting: chosen) { m in
                Button(Strings.Scheduled.sendNow) { before = store.error; store.sendScheduledNow(conversation, m.id) }
                Button(Strings.Scheduled.changeTime) { moving = m }
                Button(Strings.Common.delete, role: .destructive) { deleting = m }
            }
            .confirmationDialog(Strings.Chat.deleteMessageQuestion, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { m in
                Button(Strings.Common.delete, role: .destructive) { before = store.error; store.deleteScheduled(conversation, m.id) }
            } message: { _ in Text(Strings.Scheduled.wontSend) }
            .sheet(item: $moving) { m in
                ScheduleTimeSheet(action: Strings.Common.save, initial: max(Date(timeIntervalSince1970: m.send_at), Date().addingTimeInterval(3600))) { at in
                    before = store.error
                    store.reschedule(conversation, m.id, at: at)
                }
            }
        }
        .onAppear { store.loadScheduled(conversation) }
    }

    @ViewBuilder private var content: some View {
        if let items = store.scheduled.of(conversation) {
            if items.isEmpty {
                VStack(spacing: 8) {
                    PairxAnimationImage(animation: .scheduled).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                    Text(saved ? Strings.Scheduled.emptyReminders
                         : Strings.Scheduled.empty)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8).listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(items) { m in
                        Button { chosen = m } label: { row(m) }.buttonStyle(.plain)
                    }
                } footer: {
                    Text(Strings.Scheduled.note)
                }
            }
        } else if !store.scheduled.error.isEmpty {
            Text(store.scheduled.error).foregroundStyle(.secondary)
            Button(Strings.Common.retry) { store.loadScheduled(conversation) }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func row(_ m: ScheduledMessage) -> some View {
        let time = ScheduledTime.text(m.send_at)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text(time).font(.subheadline.weight(.semibold)).foregroundStyle(m.failure != nil ? Color.red : Color.friendsAccent)
                if m.silent == true { Text(Strings.Scheduled.silentSuffix).font(.caption).foregroundStyle(.secondary) }
            }
            // A protected chat's message this device could not open: it says so instead of an empty line.
            Text(m.text.isEmpty && m.sealed != nil ? Strings.Chat.sealedUnverified : m.text).font(.body).foregroundStyle(Color.friendsText).lineLimit(3)
            if let failure = m.failure { Text(Strings.Scheduled.failedPrefix + failure).font(.footnote).foregroundStyle(Color.red).lineLimit(3) }
        }
        .padding(.vertical, 4).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([time, m.silent == true ? Strings.Scheduled.silent : nil, m.text, m.failure.map { Strings.Scheduled.failedPrefixLower + $0 }].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The moment for «Отправить позже», «Напомнить» and «Изменить время»: at least a minute ahead and at most a year; the server keeps them no further.
struct ScheduleTimeSheet: View {
    let action: String
    let pick: (Date) -> Void
    @State private var date: Date
    @State private var picked = false
    @Environment(\.dismiss) private var dismiss

    /// The week starts on Monday, as a Russian calendar does.
    private static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = AppLanguage.locale; value.firstWeekday = 2
        return value
    }

    init(action: String, initial: Date, pick: @escaping (Date) -> Void) {
        self.action = action; self.pick = pick
        _date = State(initialValue: min(max(initial, ScheduledTime.earliest()), ScheduledTime.latest()))
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker(Strings.Scheduled.when, selection: $date, in: ScheduledTime.earliest()...ScheduledTime.latest())
                    .datePickerStyle(.graphical)
                    .environment(\.locale, AppLanguage.locale)
                    .environment(\.calendar, Self.calendar)
            }
            .navigationTitle(action == Strings.Common.save ? Strings.Scheduled.changeTime : action == Strings.Chat.remind ? Strings.Chat.remind : Strings.Scheduled.sendLater)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action) {
                        // Once: a second quick tap while the sheet closes is not another message.
                        guard !picked else { return }
                        picked = true
                        // A moment that passed while the sheet was open goes a minute ahead.
                        pick(max(date, ScheduledTime.earliest())); dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}
