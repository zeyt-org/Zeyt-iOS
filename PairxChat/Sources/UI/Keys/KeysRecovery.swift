import SwiftUI
import UniformTypeIdentifiers
import ZeytCrypto

/// «Код восстановления» (owner): 32 characters in 8 groups, shown once. The person
/// proves they kept it before the backup is saved. Checking opens the service's backup with the code and changes nothing.
struct KeysRecoverySheet: View {
    @ObservedObject var keys: KeysStore
    /// Where it begins: its own page, a new code at once (KeysKeepAccess.swift), or the rare «Код восстановления ещё у вас?».
    enum Start { case overview, create, reminder }
    var start = Start.overview
    /// Back from a new code to the page that asked for it; without one, to the code's own page.
    var back: (() -> Void)?
    let close: () -> Void
    private enum Page: Equatable { case overview, code(String), check, saved, checked }
    @State private var page: Page
    init(keys: KeysStore, start: Start = .overview, back: (() -> Void)? = nil, close: @escaping () -> Void) {
        self.keys = keys; self.start = start; self.back = back; self.close = close
        // The first code needs no hour: it is shown at once, not after a glimpse of the page before it.
        let code = start == .create && keys.backup?.exists != true ? keys.newRecoveryCode() : nil
        _page = State(initialValue: start == .reminder ? .check : code.map(Page.code) ?? .overview)
    }
    @State private var confirmDelete = false
    @State private var neededByFiles = false
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        Group {
            switch page {
            case .overview: overview
            case .code(let code):
                KeysRecoveryCodePages(keys: keys, code: code, back: back ?? { page = .overview }) { await keys.saveRecoveryCode($0) } done: { page = .saved }
            case .check: check
            case .saved: done(Strings.Keys.recoverySavedTitle, Strings.Keys.recoverySavedNote)
            case .checked: done(Strings.Keys.recoveryCheckedTitle, Strings.Keys.recoveryCheckedNote)
            }
        }
        .holdsSheet(keys.busy || { if case .code = page { return true }; return false }())
        .onChange(of: page) { _ in keys.clearNotice() }
        .onDisappear { if start == .reminder { keys.codeCheckClosed() } }
    }

    private var exists: Bool { keys.backup?.exists == true }

    private var overview: some View {
        AuthStep(title: Strings.Keys.recoveryTitle, subtitle: subtitle, back: close, closes: true, busy: keys.busy) {
            Image(systemName: exists ? "key.horizontal.fill" : "key.horizontal").font(.system(size: 72, weight: .light))
                .foregroundStyle(Color(uiColor: .pairxAccent)).frame(maxWidth: .infinity).padding(.top, 48).accessibilityHidden(true)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            if exists {
                AuthPrimaryButton(title: Strings.Keys.recoveryCheck) { page = .check }
                // The rarer two in one glass menu, not a column of links under the button.
                AuthOtherWays(title: Strings.Keys.moreActions) {
                    Button(Strings.Keys.recoveryReplace, systemImage: "arrow.triangle.2.circlepath") { generate() }
                    Button(Strings.Keys.recoveryDelete, systemImage: "trash", role: .destructive) {
                        // While «Файлы» are on the code is replaced, never deleted.
                        if keys.backup?.requiredByFiles == true { neededByFiles = true } else { confirmDelete = true }
                    }
                }
            } else {
                AuthPrimaryButton(title: Strings.Keys.recoveryCreate) { generate() }
            }
        }
        .alert(Strings.Keys.recoveryDeleteQuestion, isPresented: $confirmDelete) {
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Keys.recoveryDelete, role: .destructive) {
                Task { if await keys.prepareRecoveryChange() { _ = await keys.deleteRecoveryCode() } }
            }
        } message: { Text(Strings.Keys.recoveryDeleteNote) }
        .alert(Strings.Keys.recoveryFilesTitle, isPresented: $neededByFiles) {
            Button(Strings.Keys.recoveryReplace) { generate() }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { Text(Strings.Keys.recoveryFilesNote) }
    }
    /// A code that is there changes an hour after it began (В2): until then the sheet says when.
    private var subtitle: String {
        guard exists else { return Strings.Keys.recoveryNote }
        if let wait = keys.backupWait {
            let time = wait.endsAt.formatted(date: .omitted, time: .shortened)
            return wait.endsAt > Date() ? Strings.Keys.backupWaitNote(time) : Strings.Keys.backupWaitReady
        }
        return keys.recoveryRecordUnfinished ? Strings.RecoveryCode.unfinished : Strings.Keys.recoveryExistsNote
    }
    private func generate() {
        Task {
            guard await keys.prepareRecoveryChange(), let code = keys.newRecoveryCode() else { return }
            page = .code(code)
        }
    }

    private var check: some View {
        // The rare «Код восстановления ещё у вас?» is the same entry — from «Пароли», by the camera or typed — under its own words.
        let reminder = start == .reminder
        return KeysCodeEntry(title: reminder ? Strings.KeepAccess.checkTitle : Strings.Keys.recoveryCheck,
                             subtitle: reminder ? Strings.KeepAccess.checkNote : Strings.RecoveryCode.checkNote,
                             action: Strings.Keys.recoveryCheck, back: reminder ? nil : { page = .overview }, close: reminder ? close : nil,
                             busy: keys.busy, notice: keys.notice, passwords: KeysPasswords.of(keys),
                             // The code is lost: the page that replaces it, which also says when an hour has to pass first.
                             other: reminder ? (Strings.KeepAccess.newCode, { page = .overview; generate() }) : nil,
                             clear: { keys.clearNotice() }) { code in
            if await keys.checkRecoveryCode(code) { page = .checked }
        }
    }

    private func done(_ title: String, _ note: String) -> some View {
        AuthStep(title: title, subtitle: note, back: close, closes: true) {
            Image(systemName: "checkmark.shield.fill").font(.system(size: 64)).foregroundStyle(.green).frame(maxWidth: .infinity).padding(.top, 24).accessibilityHidden(true)
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done, action: close)
        }
    }
}

/// A new code, shown once, with the ways to keep it: the password manager, a sheet to print or a PDF of
/// it, the clipboard for a minute. `keep` saves the copy under the code only after the code came back from where it was
/// kept: the record is read, the sheet scanned, the file opened — or three groups typed, when the person wrote it down.
struct KeysRecoveryCodePages: View {
    @ObservedObject var keys: KeysStore
    let code: String
    let back: () -> Void
    let keep: (String) async -> Bool
    let done: () -> Void

    /// Where the code is read back from.
    private enum Source: Equatable { case record, sheet, file, groups }
    private enum Page: Equatable { case show, check(Source), scan }
    @State private var page = Page.show
    @State private var recorded = false
    @State private var printed = false
    @State private var filed = false
    @State private var copied = false
    /// The last way used is the one checked.
    @State private var last = Source.groups
    /// The code came back as it is: only saving is left.
    @State private var proved = false
    @State private var notice: String?
    /// One of the system's sheets is up.
    @State private var waiting = false
    @State private var asking: Source?
    @State private var exported: RecoverySheetFile?
    @State private var choosing = false
    @State private var screenshot = false
    @State private var leaving = false
    @State private var asked: [Int] = []
    @State private var typed = ["", "", ""]
    @FocusState private var focus: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var groups: [String] { code.split(separator: "-").map(String.init) }
    private var columns: Int { typeSize.isAccessibilitySize ? 1 : typeSize > .xLarge ? 2 : 4 }

    var body: some View {
        Group {
            switch page {
            case .show: show
            case .check(.groups): verify(asked)
            case .check(let source): check(source)
            case .scan:
                KeysScanView(title: Strings.RecoveryCode.checkSheetTitle, hint: Strings.RecoveryCode.scanHint,
                             found: { _ in page = .check(.sheet); finish() }, close: { page = .check(.sheet) }, refuse: refusal)
            }
        }
        .keysCover(paused: waiting || keys.busy)
        .onChange(of: page) { now in
            keys.clearNotice(); notice = nil
            // What was proved is one way's: another one is read back anew.
            if now == .show { proved = false }
        }
    }

    // MARK: The code

    private var show: some View {
        AuthStep(title: Strings.Keys.recoveryShowTitle, subtitle: Strings.RecoveryCode.showNote, back: leave) {
            // Two rows of four, as on the sheet: the ways to keep it and what they mean stay above the button.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    VStack(spacing: 1) {
                        Text("\(index + 1)").font(.caption2.monospacedDigit()).foregroundStyle(muted)
                        Text(group).font(.system(.title3, design: .monospaced).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(groups.map { $0.map(String.init).joined(separator: " ") }.joined(separator: ", "))
            // Over the ways: under them it would be behind the button.
            AuthNotice(text: notice ?? "")
            ProfileGroup(Strings.RecoveryCode.ways, footer: Strings.RecoveryCode.limit) {
                KeysWayRow(title: Strings.RecoveryCode.passwords, note: Strings.RecoveryCode.passwordsNote, action: record) { PairxGlyph.image("key.horizontal", size: 19) }
                ProfileDivider()
                KeysWayRow(title: Strings.RecoveryCode.print, note: Strings.RecoveryCode.printNote, done: printed, action: { asking = .sheet }) { PairxGlyph.image("printer", size: 19) }
                ProfileDivider()
                KeysWayRow(title: Strings.RecoveryCode.pdf, note: Strings.RecoveryCode.pdfNote, done: filed, action: { asking = .file }) {
                    Image("type-pdf").renderingMode(.template).resizable().scaledToFit().frame(width: 27, height: 27)
                }
                ProfileDivider()
                KeysWayRow(title: copied ? Strings.Keys.recoveryCopied : Strings.Keys.recoveryCopy, note: Strings.RecoveryCode.copyNote, done: copied, action: copy) {
                    PairxGlyph.image("doc.on.doc", size: 18)
                }
            }
            .disabled(waiting).padding(.top, notice == nil ? 14 : 4)
        } actions: {
            AuthPrimaryButton(title: Strings.Keys.recoveryWrittenDown, enabled: !waiting) { check(from: last) }
        }
        .alert(Strings.RecoveryCode.sheetWhere, isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { way in
            Button(way == .file ? Strings.Common.save : Strings.RecoveryCode.print) { way == .file ? export() : print() }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { way in Text(way == .file ? Strings.RecoveryCode.sheetRiskCloud : Strings.RecoveryCode.sheetRisk) }
        .alert(replaces ? Strings.RecoveryCode.leaveTitle : Strings.RecoveryCode.leaveFirstTitle, isPresented: $leaving) {
            Button(Strings.RecoveryCode.leave, role: .destructive) { back() }
            Button(replaces ? Strings.RecoveryCode.leaveStay : Strings.RecoveryCode.leaveFirstStay, role: .cancel) {}
        } message: { Text(replaces ? Strings.RecoveryCode.leaveNote : Strings.RecoveryCode.leaveFirstNote) }
        .alert(Strings.RecoveryCode.screenshotTitle, isPresented: $screenshot) {
            Button(Strings.Common.ok, role: .cancel) {}
        } message: { Text(Strings.RecoveryCode.screenshotNote) }
        .fileExporter(isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } }), document: exported, contentType: .pdf,
                      defaultFilename: Strings.RecoveryCode.sheetTitle) { result in
            switch result {
            case .success: filed = true; last = .file
            case .failure(let error): if (error as? CocoaError)?.code != .userCancelled { notice = Strings.RecoveryCode.pdfFailed }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in screenshot = true }
    }

    /// A code that is in the password manager already and opens nothing yet is not left without a word: the old one is still
    /// in force, or — with the first one — none is.
    private func leave() { if recorded { leaving = true } else { back() } }
    private var replaces: Bool { keys.backup?.exists == true }
    /// Straight on to reading it back: the system does not say whether the record was kept.
    private func record() {
        notice = nil; waiting = true
        Task {
            defer { waiting = false }
            do {
                let name = try await keys.recoveryRecordName()
                // Before the system is asked, as it does not say what came of it; taken back only when it refused.
                let before = keys.recoveryRecordPending
                keys.recoveryRecordPending = true
                do { try await KeysPasswords.of(keys).save(user: name, password: code, title: Strings.RecoveryCode.recordTitle) } catch {
                    keys.recoveryRecordPending = before
                    throw error
                }
                recorded = true; last = .record
                page = .check(.record)
            } catch PasswordsFailure.cancelled {
            } catch is PasswordsFailure { notice = Strings.RecoveryCode.saveFailed
            } catch { notice = KeysStore.message(error) }
        }
    }
    private func print() {
        notice = nil
        guard let pdf = RecoverySheet.pdf(code: code) else { return }
        waiting = true
        Task {
            if await RecoverySheet.print(pdf) { printed = true; last = .sheet }
            waiting = false
        }
    }
    private func export() {
        notice = nil
        exported = RecoverySheet.pdf(code: code).map(RecoverySheetFile.init(data:))
    }
    /// On this phone only (never Handoff's shared pasteboard), and gone after a minute.
    private func copy() {
        UIPasteboard.general.setItems([[UTType.plainText.identifier: code]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        copied = true
    }

    // MARK: Reading it back

    private func check(from source: Source) {
        // Three groups to type back, in order: proof the code is kept somewhere.
        if source == .groups { asked = Array((0..<groups.count).shuffled().prefix(3)).sorted(); typed = ["", "", ""] }
        page = .check(source)
    }

    private func check(_ source: Source) -> some View {
        let record = source == .record
        return AuthStep(title: record ? Strings.RecoveryCode.checkRecordTitle : Strings.RecoveryCode.checkSheetTitle,
                        subtitle: record ? Strings.RecoveryCode.checkRecordNote : source == .file ? Strings.RecoveryCode.checkPdfNote : Strings.RecoveryCode.checkSheetNote,
                        back: { page = .show }, busy: keys.busy) {
            Group {
                switch source {
                case .record: PairxGlyph.image("key.horizontal", size: 72, weight: .light)
                case .file: Image("type-pdf").renderingMode(.template).resizable().scaledToFit().frame(width: 96, height: 96)
                default: PairxGlyph.image("qrcode.viewfinder", size: 72, weight: .light)
                }
            }
            .foregroundStyle(Color(uiColor: .pairxText)).frame(maxWidth: .infinity).padding(.vertical, 24).accessibilityHidden(true)
            if record { Text(Strings.RecoveryCode.checkRecordCloud).font(.footnote).foregroundStyle(muted) }
            AuthNotice(text: notice ?? keys.notice ?? "")
        } actions: {
            if proved {
                AuthPrimaryButton(title: Strings.Common.save, busy: keys.busy) { finish() }
            } else {
                AuthPrimaryButton(title: record ? Strings.RecoveryCode.checkRecord : source == .file ? Strings.RecoveryCode.pickPdf : Strings.RecoveryCode.checkSheet,
                                  busy: keys.busy, enabled: !waiting) {
                    notice = nil; keys.clearNotice()
                    switch source {
                    case .record: readRecord()
                    case .file: choosing = true
                    default: page = .scan
                    }
                }
                others(than: source)
            }
        }
        .recoverySheetPicker($choosing, take: { text in
            if let wrong = refusal(text) { notice = wrong; return false }
            finish()
            return true
        }) { notice = $0 }
    }
    /// The other ways to prove it: one is a button, more are a menu.
    @ViewBuilder private func others(than source: Source) -> some View {
        let more = [recorded ? Source.record : nil, printed || filed ? .sheet : nil, filed ? .file : nil].compactMap { $0 }.filter { $0 != source }
        if more.isEmpty {
            AuthSecondaryButton(title: Strings.RecoveryCode.typeGroups) { check(from: .groups) }.disabled(keys.busy || waiting)
        } else {
            AuthOtherWays {
                if more.contains(.record) { Button(Strings.RecoveryCode.checkRecord, systemImage: "key") { check(from: .record) } }
                if more.contains(.sheet) { Button(Strings.RecoveryCode.checkSheet, systemImage: "qrcode.viewfinder") { check(from: .sheet) } }
                if more.contains(.file) { Button(Strings.RecoveryCode.pickPdf, systemImage: "doc") { check(from: .file) } }
                Button(Strings.RecoveryCode.typeGroups, systemImage: "character.cursor.ibeam") { check(from: .groups) }
            }.disabled(keys.busy || waiting)
        }
    }

    private func refusal(_ text: String) -> String? {
        let reading = RecoveryQR.read(text)
        if case .code(let scanned) = reading { return scanned == code ? nil : Strings.RecoveryCode.otherSheet }
        return RecoveryQR.refusal(reading)
    }
    private func readRecord() {
        waiting = true
        Task {
            defer { waiting = false }
            do {
                switch RecoveryRecord.code(try await KeysPasswords.of(keys).pick()) {
                case code: finish()
                case nil: notice = Strings.RecoveryCode.notInRecord
                default: notice = Strings.RecoveryCode.otherRecord
                }
            } catch PasswordsFailure.cancelled {
            } catch PasswordsFailure.nothing { notice = Strings.RecoveryCode.noRecordSaved
            } catch { notice = Strings.RecoveryCode.passwordsFailed }
        }
    }
    private func finish() {
        proved = true
        Task { if await keep(code) { done() } }
    }

    private func verify(_ indexes: [Int]) -> some View {
        let correct = indexes.enumerated().allSatisfy { groups[$0.element] == typed[$0.offset].uppercased().replacingOccurrences(of: " ", with: "") }
        return AuthStep(title: Strings.Keys.recoveryVerifyTitle, subtitle: Strings.Keys.recoveryVerifyNote, back: { page = .show }, busy: keys.busy) {
            ForEach(Array(indexes.enumerated()), id: \.offset) { slot, index in
                HStack(spacing: 12) {
                    Text(Strings.Keys.recoveryGroup(index + 1)).foregroundStyle(muted).frame(width: 88, alignment: .leading)
                    TextField("XXXX", text: $typed[slot]).font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable)
                        .focused($focus, equals: slot).submitLabel(slot == 2 ? .done : .next)
                        .onSubmit { focus = slot < 2 ? slot + 1 : nil }
                        .onChange(of: typed[slot]) { value in
                            let letters = value.uppercased().filter { $0.isLetter || $0.isNumber }
                            // A pasted run of groups spreads over the next fields.
                            if letters.count > 4 {
                                var rest = Substring(letters)
                                for next in slot..<typed.count { typed[next] = String(rest.prefix(4)); rest = rest.dropFirst(4) }
                                focus = nil
                                return
                            }
                            let cleaned = String(letters)
                            if cleaned != value { typed[slot] = cleaned } else if cleaned.count == 4, slot < 2 { focus = slot + 1 }
                        }
                }
                .padding(.horizontal, 16).frame(minHeight: 56)
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.red, lineWidth: typed[slot].count == 4 && groups[index] != typed[slot] ? 1.5 : 0))
            }
            if typed.allSatisfy({ $0.count == 4 }) && !correct { AuthNotice(text: Strings.Keys.recoveryMismatch) }
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.save, busy: keys.busy, enabled: correct) {
                Task { if await keep(code) { done() } }
            }
        }
        .onAppear { focus = 0 }
    }
}
