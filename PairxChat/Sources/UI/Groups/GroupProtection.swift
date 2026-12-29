import SwiftUI

/// «Сквозное шифрование» of an open group, for its owner: what turning it
/// on means, who has to update first, and the button. Nobody is taken out for it, and it cannot be turned off.
struct GroupProtectionSheet: View {
    @ObservedObject var model: GroupInfoModel
    let close: () -> Void
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .title) private var markSize: CGFloat = 34

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    Image(systemName: "lock.fill").font(.system(size: markSize, weight: .semibold)).foregroundStyle(Color(uiColor: .pairxAccent))
                        .frame(width: 76, height: 76).background(Color(uiColor: .pairxAccent).opacity(0.14), in: Circle())
                        .padding(.top, 34).padding(.bottom, 6).accessibilityHidden(true)
                    Text(Strings.Group.protectTitle).font(.system(size: titleSize, weight: .bold)).multilineTextAlignment(.center)
                    Text(Strings.Group.protectText).font(.body).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.center)
                    // Why the button is off, above the people who go in: in a big group it was a long way down the list.
                    // People wait for an update; a bot is never in a protected group: it has to leave first (`bots_present`).
                    if let people = model.protectionBlockers?.filter({ !$0.isBot }), !people.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(Strings.GroupAdd.waiting).font(.subheadline.weight(.semibold))
                            ForEach(people) { member in
                                Label(GroupProtectionSheet.line(member, model.protectionReasons[member.id]), systemImage: "arrow.down.app")
                                    .font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                    if let bots = model.protectionBlockers?.filter(\.isBot), !bots.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(Strings.Bots.groupProtectBlocked).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                            ForEach(bots) { member in
                                Label(member.name, systemImage: "cpu").font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                    // Exactly these people, with these roles, go in: what the server adds later is not sealed. A bot is
                    // named above, as the one that has to leave first.
                    if let people = model.protectionPeople?.filter({ !$0.isBot }), !people.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(Strings.Group.protectPeople).font(.subheadline.weight(.semibold))
                            ForEach(people) { member in
                                Label(GroupProtectionSheet.line(member), systemImage: "person").font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                    if !model.notice.isEmpty { Text(model.notice).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
                }.padding(.horizontal, 28).frame(maxWidth: .infinity)
            }
            VStack(spacing: 14) {
                if model.protectionBlockers == nil || model.busy {
                    ProgressView().frame(height: 50)
                } else {
                    // The button's own disabled look: grey with readable words, as on the other steps.
                    AuthPrimaryButton(title: Strings.Group.protectOn, enabled: model.protectionBlockers?.isEmpty == true) { model.protect(then: close) }
                }
                AuthSecondaryButton(title: Strings.Common.cancel) { close() }
            }.padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 20)
        }
        // The app's own background, as its other sheets have: the system's glass would take the colours of the page under it.
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
        .presentationBackground(Color(uiColor: .appBackground))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear { model.checkProtection() }
    }
}

extension GroupProtectionSheet {
    /// «Анна · администратор»: a person and the role they get in the protected group.
    static func line(_ member: ChatGroupMember) -> String {
        switch member.role {
        case "owner": member.name + " · " + Strings.Group.roleOwner
        case "admin": member.name + " · " + Strings.Group.roleAdmin
        default: member.name
        }
    }

    /// «Анна — нужно обновить Zeyt»: a person who keeps protection from being turned on, and what is missing.
    static func line(_ member: ChatGroupMember, _ why: GroupRefusal?) -> String {
        let reason = switch why {
        case .noKey: Strings.GroupAdd.rowNoKey
        case .noDevice: Strings.GroupAdd.rowNoDevice
        default: Strings.GroupAdd.rowOutdated
        }
        return member.name + " — " + reason
    }
}

/// «В группе не осталось администраторов» for the member who joined first (section 3.4): one card, one button.
struct GroupClaimAdminCard: View {
    @ObservedObject var model: GroupInfoModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(Strings.Group.claimAdminTitle, systemImage: "person.crop.circle.badge.exclamationmark").font(.headline)
            Text(Strings.Group.claimAdminText).font(.subheadline).foregroundStyle(Color.friendsMuted)
            AuthPrimaryButton(title: Strings.Group.claimAdminButton) { model.claimAdmin() }
        }.friendsCard()
    }
}

/// The owner has no device left in the protected group (section 3.4): whoever may take over begins it here, and until it
/// takes effect everyone sees who does, and when.
struct GroupSuccessionCard: View {
    @ObservedObject var model: GroupInfoModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(Strings.Group.successionTitle, systemImage: "person.crop.circle.badge.clock").font(.headline).accessibilityAddTraits(.isHeader)
            Text(text).font(.subheadline).foregroundStyle(Color.friendsMuted)
            if model.succession.successor == nil {
                AuthPrimaryButton(title: Strings.Group.successionBegin, enabled: !model.busy) { model.changeOwner(.begin) }
            } else {
                if model.succession.mine, let due = model.successionDue, due <= Date() {
                    AuthPrimaryButton(title: Strings.Group.successionFinish, enabled: !model.busy) { model.changeOwner(.finish) }
                }
                if model.succession.mayCancel {
                    AuthSecondaryButton(title: Strings.Group.successionCancel) { model.changeOwner(.cancel) }.disabled(model.busy)
                }
            }
        }.friendsCard()
    }

    private var text: String {
        guard model.succession.successor != nil else { return Strings.Group.successionText }
        guard let due = model.successionDue else { return Strings.Group.successionOwnerBack }
        let day = due.formatted(date: .long, time: .shortened)
        return model.succession.mine ? Strings.Group.successionMine(day) : Strings.Group.successionOther(model.successorName, day)
    }
}
