import CryptoKit
import FileProvider
import Foundation
import ZeytCrypto

/// Checks of «Файлы» in the Simulator on the loopback stand (macos/scripts/files-stand.py), as the Mac's «Zeyt Dev» copy does them: a Debug build with `ZEYT_INSTANCE=Dev` started with flags. Brand.launch
/// gives nothing in the app itself or a release build, so none of this ever runs there.
extension FilesSetup {
    /// `--session=<refresh>`: the stand's test account is signed in before the launch restores the session, as
    /// files-account.py does for the Mac copy. Never a real account: the stand is on this Mac only.
    nonisolated static func signInForCheck() async {
        guard let secret = Brand.launch("--session="), !secret.isEmpty, Brand.api.hasPrefix("http://127.0.0.1:") else { return }
        try? await KeychainTokenStore().set(secret)
    }

    /// `--files=<route>`: the profile opens that page of «Файлы» (`files`, `files:all`, `files:folder:<path>`, `files:bin`,
    /// `files:settings`), for screenshots of a check.
    static var routeForCheck: String? { Brand.launch("--files=").map { $0.hasPrefix("files") ? $0 : "files" } }
    /// `--files-state=offline|error|waiting|joining|removed`: the demonstration shows no network, a list that failed, a waiting iPhone
    /// or one removed on another device, so the scenes can be looked at; nothing of it in the demonstration's screens.
    static var stateForCheck: String? {
        #if DEBUG
        Brand.launch("--files-state=")
        #else
        nil
        #endif
    }

    /// `--files-on` turns «Файлы» on once this iPhone is confirmed, as the button would; with `--files-code=<code>` also the
    /// recovery code's step. `--files-enter=<code>`: a waiting iPhone lets itself in. `--files-off`: what «Отключить
    /// файлы на этом iPhone» does, at the end of a check.
    func turnOnForCheck(client: AuthClient?) {
        if Brand.launch("--files-off") != nil {
            Task { await disable(); NSLog("Zeyt Dev files: off") }
            return
        }
        if let code = Brand.launch("--files-enter=") {
            Task { NSLog("Zeyt Dev files: enter \(String(describing: await FilesConnection.shared.enterCode(code)))") }
            return
        }
        guard Brand.launch("--files-on") != nil else { return }
        Task {
            for _ in 0..<300 where !possible { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            NSLog("Zeyt Dev files: confirmed=\(possible)")
            if !on { await enable(client: client) }
            NSLog("Zeyt Dev files: on=\(on) problem=\(problem ?? "-")")
            if on, let code = Brand.launch("--files-code=") {
                // The account's first code, as the setup sheet makes it: the engine's console Mac
                // (isomorph/crates/remote/examples/stand_mac.rs) takes the account key from this copy.
                if let keys = AppKeys.shared.store, keys.backup?.exists != true, let normal = try? recoveryCodeNormalize(code: code) {
                    NSLog("Zeyt Dev files: backup saved=\(await keys.saveRecoveryCode(normal))")
                }
                NSLog("Zeyt Dev files: code \(String(describing: await FilesConnection.shared.finishSetup(code: code)))")
            }
        }
    }
}

/// `--files-probe` (DEBUG): the cost of the extension's service for Docs' signatures, measured in the Simulator. The
/// domain is added without an account (the extension serves without one); every call goes through the gate. Writes
/// `files-probe.json` to the app's caches: the first connection, the median and p95 of a batch of 1 and of 20, and —
/// for each time the extension was ended from outside (`--files-probe-kills=N`, the check's script ends it while the
/// app waits) — the first call after it and how many of 5 calls sent together came back.
@MainActor enum FilesProbe {
    static func runForCheck() {
        #if DEBUG
        // A document's epoch on the stand (Docs, sealDocEpoch/openDocEpoch through the gate): `--files-seal-epoch=
        // <volume>|<doc id hex>|<epoch>` seals one here, `--files-open-epoch=<volume>|<record b64>|<signature b64>` opens
        // one another device sealed. Writes `files-epoch.json` to the caches; k_e only as its SHA-256.
        if let seal = Brand.launch("--files-seal-epoch=") { Task { await epoch(seal: seal) } }
        if let open = Brand.launch("--files-open-epoch=") { Task { await epoch(open: open) } }
        // `--files-who`: once the app knows the account it is signed in to, asks the extension for its storage's access
        // (driveAccess) and writes `files-who.json`: whether a token came back (never the token), the account it is of,
        // and whether «Файлы» are still set up here. With an app signed in to another account than the storage's, the
        // gate refuses and «Файлы» go.
        if Brand.launch("--files-who") != nil { Task { await who() } }
        guard Brand.launch("--files-probe") != nil else { return }
        let kills = Int(Brand.launch("--files-probe-kills=") ?? "") ?? 0
        Task { await run(kills: kills) }
        #endif
    }

    #if DEBUG
    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }
    private static func call(_ count: Int) async -> Bool {
        let items = (0..<count).map { Data(repeating: UInt8($0), count: 64) }
        let back: [Data] = await FilesConnection.shared.ask([]) { proxy, done in proxy.probe(items, reply: done) }
        return back.count == count
    }
    private static func stats(_ values: [Double]) -> [String: Double] {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return [:] }
        return ["median": sorted[sorted.count / 2], "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))],
                "min": sorted[0], "max": sorted[sorted.count - 1]]
    }

    /// Waits until the engine answers for `volume` (the extension joined the storage): its generation, or nil.
    private static func ready(_ volume: String) async -> Int64? {
        for _ in 0..<90 {
            let generation: Int64 = await FilesConnection.shared.ask(-1) { proxy, done in proxy.currentGeneration(volume: volume, reply: done) }
            if generation >= 0 { return generation }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return nil
    }
    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func unhex(_ text: String) -> Data {
        var out = Data(); var index = text.startIndex
        while index < text.endIndex, let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex) {
            if let byte = UInt8(text[index..<next], radix: 16) { out.append(byte) }
            index = next
        }
        return out
    }
    private static func save(_ out: [String: Any]) {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("files-epoch.json")
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url) }
        NSLog("ZeytProbe: epoch done")
    }

    private static func who() async {
        for _ in 0..<60 where AppKeys.shared.account == nil { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        let before = FilesShared.config()?.account
        NSLog("ZeytProbe: who asks (signed in: \(AppKeys.shared.account != nil), storage: \(before != nil))")
        let access: (String?, String?, String?) = await FilesConnection.shared.ask((nil, nil, nil)) { proxy, done in
            proxy.driveAccess { base, token, account, _ in done((base, token, account)) }
        }
        NSLog("ZeytProbe: who answered (token: \(access.1 != nil))")
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let out: [String: Any] = [
            "signedIn": AppKeys.shared.account ?? "", "storageBefore": before ?? "", "token": access.1 != nil,
            "tokenOf": access.2 ?? "", "storageAfter": FilesShared.config()?.account ?? "",
            "domain": ((try? await NSFileProviderManager.domains()) ?? []).contains { $0.identifier == FilesShared.domain.identifier },
        ]
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("files-who.json")
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url) }
        NSLog("ZeytProbe: who done")
    }

    private static func epoch(seal: String) async {
        let parts = seal.split(separator: "|").map(String.init)
        guard parts.count == 3, let number = UInt32(parts[2]) else { return save(["error": "arguments"]) }
        let generation = await ready(parts[0])
        let doc = unhex(parts[1])
        let sealed: (Data?, Data?, Data?) = await FilesConnection.shared.ask((nil, nil, nil)) { proxy, done in
            proxy.sealDocEpoch(volume: parts[0], docId: doc, epoch: number) { record, signature, key, _ in done((record, signature, key)) }
        }
        var out: [String: Any] = ["generation": generation ?? -1, "sealed": sealed.0 != nil]
        if let record = sealed.0, let signature = sealed.1, let key = sealed.2 {
            out["record"] = record.base64EncodedString(); out["signature"] = signature.base64EncodedString(); out["keySha256"] = hash(key)
        }
        save(out)
    }

    private static func epoch(open: String) async {
        let parts = open.split(separator: "|").map(String.init)
        guard parts.count == 3, let record = Data(base64Encoded: parts[1]), let signature = Data(base64Encoded: parts[2]) else {
            return save(["error": "arguments"])
        }
        _ = await ready(parts[0])
        let key: Data? = await FilesConnection.shared.ask(nil) { proxy, done in
            proxy.openDocEpoch(volume: parts[0], record: record, signature: signature) { key, _ in done(key) }
        }
        save(["opened": key != nil, "keySha256": key.map(hash) ?? ""])
    }

    private static func run(kills: Int) async {
        var out: [String: Any] = [:]
        try? await NSFileProviderManager.add(FilesShared.domain)
        out["domain"] = (try? await NSFileProviderManager.domains())?.first { $0.identifier == FilesShared.domain.identifier }
            .map { ["userEnabled": $0.userEnabled] } ?? "none"
        out["root"] = await FilesConnection.shared.root() != nil
        // Another caller's secret: refused, and nothing else answers it.
        out["wrongSecretRefused"] = await FilesConnection.shared.gateRefuses(Data(repeating: 7, count: 32))
        out["emptySecretRefused"] = await FilesConnection.shared.gateRefuses(Data())
        // A document's call through the gate passes the extension's check (fromZeyt) and reaches the engine: without
        // an account the engine is not there, so it answers nil after the extension's wait for it (~10 s). A refusal
        // of the check would answer at once.
        var started = now()
        let sealed: Bool = await FilesConnection.shared.ask(false) { proxy, done in
            proxy.sealDocEpoch(volume: "probe", docId: Data(repeating: 1, count: 16), epoch: 1) { record, _, _, _ in done(record != nil) }
        }
        out["docThroughGate"] = ["ms": now() - started, "sealed": sealed]
        started = now()
        let first = await call(1)
        out["first"] = ["ok": first, "ms": now() - started]
        for size in [1, 20] {
            var times: [Double] = [], failed = 0
            for _ in 0..<100 {
                started = now()
                if !(await call(size)) { failed += 1 }
                times.append(now() - started)
            }
            out["batch\(size)"] = stats(times).merging(["failed": Double(failed)]) { a, _ in a }
        }
        var colds: [[String: Any]] = []
        for round in 0..<kills {
            NSLog("ZeytProbe: kill \(round)")
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            started = now()
            let ok = await call(1)
            let cold = now() - started
            // The call after a lost one: a new connection through the gate to an extension the system starts again.
            started = now()
            let again = await call(1)
            let reconnect = now() - started
            // Five together right after: none may be lost.
            async let a = call(1); async let b = call(1); async let c = call(1); async let d = call(1); async let e = call(1)
            let together = await [a, b, c, d, e].filter { $0 }.count
            colds.append(["ok": ok, "ms": cold, "again": again, "againMs": reconnect, "together": together])
        }
        out["cold"] = colds
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("files-probe.json")
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url) }
        NSLog("ZeytProbe: done")
    }
    #endif
}
