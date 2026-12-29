import Foundation

/// Sticker sets people make, in the demonstration: the `sticker_*` operations as
/// pairx-stickers answers them, on sets kept in memory. Their pictures are drawn on the device from the emoji
/// (StickerImages), so the demonstration never loads anything.
@MainActor final class DemoStickerSets {
    private struct Entry { var set: MadeStickerSet; var owner: String }
    private var sets: [Entry] = []
    private var library: [String] = []
    private var archived: Set<String> = []
    private var favorites: [String] = []
    private var nextSticker = 7000
    /// The demonstration's import: it runs on the clock, four stickers a second.
    private var importing: (id: String, started: Date, set: String?)?
    private var importCount = 0
    /// What the demo «Telegram» set holds: pictures drawn from emoji, the two video stickers, one animated (left out).
    private static let importEmoji = ["🐦", "🪶", "🥚", "🌳", "☀️", "🌧️"]
    private static let importTotal = importEmoji.count + 3

    /// A set someone sent a sticker of in the demo group, not yet added.
    static let cats = "cats_daily"
    /// Video stickers: file id → the clip in the app (assets/demo/stickers,
    /// `sticker-<name>.webm` and its first frame `.png` in PairxDemo).
    static let videos: [String: String] = ["d1d0000000000000000000000000a001": "hop", "d1d0000000000000000000000000a002": "sway", "d1d0000000000000000000000000a003": "beat"]

    init(empty: Bool) {
        guard !empty else { return }
        add("study_mood", "Everyday mood", owner: "102", ["😴", "📚", "🤯", "☕", "🎉", "🙈", "🤓", "💤"])
        add("my_doodles", "My doodles", owner: demoSelfID, ["✨", "💙", "👋", "🌈"])
        add(Self.cats, "Cats for every day", owner: "104", ["😹", "😻", "🙀", "😼", "😽", "😿"])
        addVideos("bird_moves", "Bird in motion", owner: "102", [("d1d0000000000000000000000000a001", "🦘"), ("d1d0000000000000000000000000a002", "💃"), ("d1d0000000000000000000000000a003", "💙")])
        library = ["study_mood", "bird_moves", "my_doodles"]
        favorites = [sets[0].set.stickers[3].id]
    }

    /// The sticker of the demo group's message.
    var catSticker: StickerRef? { sets.first { $0.set.set == Self.cats }.map { $0.set.ref($0.set.stickers[0]) } }

    private func addVideos(_ name: String, _ title: String, owner: String, _ files: [(String, String)]) {
        let stickers = files.map { file, emoji -> MadeSticker in
            nextSticker += 1
            return MadeSticker(id: String(nextSticker), emoji: [emoji], file: file, video: true)
        }
        sets.append(Entry(set: MadeStickerSet(set: name, title: title, mine: owner == demoSelfID, added: false, stickers: stickers), owner: owner))
    }

    private func add(_ name: String, _ title: String, owner: String, _ emoji: [String]) {
        let stickers = emoji.map { e -> MadeSticker in
            nextSticker += 1
            return MadeSticker(id: String(nextSticker), emoji: [e], file: String(format: "%032x", nextSticker))
        }
        sets.append(Entry(set: MadeStickerSet(set: name, title: title, mine: owner == demoSelfID, added: false, stickers: stickers), owner: owner))
    }

    /// A sticker from `{file, emoji}` as the app sends it.
    private func made(_ input: [String: Any]?) -> MadeSticker? {
        guard let input, let file = input["file"] as? String, file.count == 32, let emoji = input["emoji"] as? [String], (1...3).contains(emoji.count) else { return nil }
        nextSticker += 1
        return MadeSticker(id: String(nextSticker), emoji: emoji, file: file, video: Self.videos[file] != nil || Self.madeVideos.contains(file))
    }

    /// Video stickers made in the demonstration: the file ids its uploader gave out (StickerImages.swift), as the server
    /// knows a file's kind.
    static var madeVideos: Set<String> = []

    private func view(_ entry: Entry) -> MadeStickerSet {
        var set = entry.set
        set.mine = entry.owner == demoSelfID
        set.added = library.contains(set.set)
        set.archived = archived.contains(set.set)
        if set.cover.map({ c in !set.stickers.contains { $0.file == c } }) ?? false { set.cover = nil }
        return set
    }

    private func libraryJSON() -> [String: Any] {
        let shown = library.filter { !archived.contains($0) }, kept = library.filter { archived.contains($0) }
        let entries = { (names: [String]) in names.compactMap { n in self.sets.first { $0.set.set == n } }.map(self.view) }
        let faves = favorites.compactMap { id -> StickerFavorite? in
            guard let entry = sets.first(where: { $0.set.stickers.contains { $0.id == id } }), let s = entry.set.stickers.first(where: { $0.id == id }) else { return nil }
            return StickerFavorite(set: entry.set.set, id: s.id, emoji: s.emoji, file: s.file)
        }
        return DemoSpaces.json(StickerLibrary(sets: entries(shown), archived: entries(kept), favorites: faves))
    }

    /// The emoji and file of a sticker before it is sent, as realtime asks pairx-stickers.
    func check(set: String, name: String) -> StickerRef? {
        guard let entry = sets.first(where: { $0.set.set == set }), let sticker = entry.set.stickers.first(where: { $0.id == name }) else { return nil }
        return entry.set.ref(sticker)
    }

    /// The set's name in a link, as pairx-stickers reads it.
    private static func importName(_ link: String) -> String? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.components(separatedBy: "addstickers/").last?.components(separatedBy: CharacterSet(charactersIn: "?#/")).first ?? ""
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        guard (1...64).contains(name.count), name.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }),
              trimmed.contains("addstickers/") || !trimmed.contains("/") else { return nil }
        return name
    }

    /// The import as `sticker_import_status` gives it; once the clock has made every sticker, its set joins the panel.
    private func importJSON(name: String) -> [String: Any] {
        guard var current = importing else { return [:] }
        let done = min(Self.importTotal, Int(Date().timeIntervalSince(current.started) * 4))
        if done == Self.importTotal, current.set == nil {
            var stickers = Self.importEmoji.map { e -> MadeSticker in
                nextSticker += 1
                return MadeSticker(id: String(nextSticker), emoji: [e], file: String(format: "%032x", nextSticker))
            }
            for (file, emoji) in [("d1d0000000000000000000000000a001", "🦘"), ("d1d0000000000000000000000000a002", "💃")] {
                nextSticker += 1
                stickers.insert(MadeSticker(id: String(nextSticker), emoji: [emoji], file: file, video: true), at: 1)
            }
            let set = "set_import\(current.id)"
            let origin = StickerSetOrigin(kind: "telegram", name: name, url: "https://t.me/addstickers/" + name)
            sets.append(Entry(set: MadeStickerSet(set: set, title: "Birds from Telegram", mine: true, added: true, stickers: stickers, source: origin), owner: demoSelfID))
            library.insert(set, at: 0)
            current.set = set
            importing = current
        }
        var answer: [String: Any] = ["import_id": current.id, "source": name, "title": "Birds from Telegram",
                                     "status": current.set == nil ? "running" : "done", "total": Self.importTotal, "done": done,
                                     "skipped": done == Self.importTotal ? 1 : 0, "animated": done == Self.importTotal ? 1 : 0]
        if let set = current.set, let entry = sets.first(where: { $0.set.set == set }) { answer["set"] = DemoSpaces.json(view(entry)) }
        return answer
    }

    /// One `sticker_*` operation, or nil when it is not one. An error is `{error, code}`.
    func handle(_ op: String, _ json: [String: Any]) -> [String: Any]? {
        guard op.hasPrefix("sticker_") else { return nil }
        func text(_ key: String) -> String { (json[key] as? String) ?? (json[key] as? NSNumber)?.stringValue ?? "" }
        let unavailable: [String: Any] = ["error": "The set is unavailable.", "code": 404]
        let index = sets.firstIndex { $0.set.set == text("set") }
        let owned = index.map { sets[$0].owner == demoSelfID } ?? false
        func stickerIndex() -> (Int, Int)? {
            for (i, entry) in sets.enumerated() { if let j = entry.set.stickers.firstIndex(where: { $0.id == text("sticker") }) { return (i, j) } }
            return nil
        }
        switch op {
        case "sticker_library": return libraryJSON()
        case "sticker_set":
            return index.map { DemoSpaces.json(view(sets[$0])) } ?? unavailable
        case "sticker_sets_mine":
            return ["sets": sets.filter { $0.owner == demoSelfID }.map { DemoSpaces.json(view($0)) }, "limit": 50]
        case "sticker_library_add":
            guard let index else { return unavailable }
            let name = sets[index].set.set
            archived.remove(name)
            if !library.contains(name) { library.insert(name, at: 0) }
            return DemoSpaces.json(view(sets[index]))
        case "sticker_library_remove":
            library.removeAll { $0 == text("set") }; archived.remove(text("set"))
            return ["done": true]
        case "sticker_library_archive":
            guard let index, library.contains(sets[index].set.set) else { return unavailable }
            if (json["archived"] as? Bool) ?? true { archived.insert(sets[index].set.set) } else { archived.remove(sets[index].set.set) }
            return DemoSpaces.json(view(sets[index]))
        case "sticker_library_order":
            let named = (json["sets"] as? [String]) ?? []
            library.sort { (named.firstIndex(of: $0) ?? .max) < (named.firstIndex(of: $1) ?? .max) }
            return libraryJSON()
        case "sticker_favorite":
            let id = text("sticker")
            favorites.removeAll { $0 == id }
            if (json["on"] as? Bool) == true { favorites.insert(id, at: 0); favorites = Array(favorites.prefix(5)) }
            return libraryJSON()
        case "sticker_report": return ["reported": true]
        case "sticker_import_preview", "sticker_import_start":
            guard let name = Self.importName(text("link")) else { return ["error": "Paste a link like t.me/addstickers/name.", "code": 400] }
            if op == "sticker_import_preview" {
                return ["source": name, "title": "Birds from Telegram", "url": "https://t.me/addstickers/" + name, "count": Self.importTotal,
                        "pictures": Self.importEmoji.count, "videos": 2, "animated": 1, "importable": Self.importTotal - 1]
            }
            if let importing, importing.set == nil { return ["error": "You’re already importing a set. Wait until it’s done.", "code": 409] }
            importCount += 1
            importing = (String(importCount), Date(), nil)
            return importJSON(name: name)
        case "sticker_import_status":
            guard importing != nil else { return [:] }
            return importJSON(name: "Birds_by_demo")
        // Made stickers: the demonstration takes any file id the app gives.
        case "sticker_upload_begin":
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            if text("kind") == "video" {
                return ["token": token, "path": "/stickers/upload/" + token, "max_bytes": 4 * 1024 * 1024, "side": 512, "kind": "video", "seconds": 3, "fps": 30]
            }
            return ["token": token, "path": "/stickers/upload/" + token, "max_bytes": 1024 * 1024, "side": 512]
        case "sticker_set_create":
            let title = text("title").trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...64).contains(title.count) else { return ["error": "The name must be 1 to 64 characters.", "code": 400] }
            var name = text("short_name").lowercased()
            if name.isEmpty { name = "set_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10)) }
            guard StickerCatalog.isName(name), name.count >= 4, name.first?.isLetter == true, !name.contains("-") else {
                return ["error": "The link name is 4 to 32 Latin letters, digits and _, starting with a letter.", "code": 400]
            }
            guard !StickerCatalog.isCarriedSet(name), !sets.contains(where: { $0.set.set == name }) else { return ["error": "This link name is taken.", "code": 409] }
            guard let first = made(json["stickers"].flatMap { ($0 as? [[String: Any]])?.first }) else { return ["error": "At least one sticker is required.", "code": 400] }
            sets.append(Entry(set: MadeStickerSet(set: name, title: title, mine: true, added: true, stickers: [first]), owner: demoSelfID))
            library.insert(name, at: 0)
            return DemoSpaces.json(view(sets[sets.count - 1]))
        case "sticker_add":
            guard let index else { return unavailable }
            guard owned else { return ["error": "This set is not yours.", "code": 403] }
            guard sets[index].set.stickers.count < 120 else { return ["error": "The set already has 120 stickers.", "code": 429] }
            guard let sticker = made(json) else { return ["error": "A sticker has 1 to 3 emoji.", "code": 400] }
            sets[index].set.stickers.append(sticker)
            return DemoSpaces.json(view(sets[index]))
        case "sticker_set_edit":
            guard let index else { return unavailable }
            guard owned else { return ["error": "This set is not yours.", "code": 403] }
            let title = text("title").trimmingCharacters(in: .whitespacesAndNewlines)
            if json["title"] != nil {
                guard (1...64).contains(title.count) else { return ["error": "The name must be 1 to 64 characters.", "code": 400] }
                sets[index].set.title = title
            }
            if json["cover"] != nil { sets[index].set.cover = sets[index].set.stickers.first { $0.id == text("cover") }?.file }
            return DemoSpaces.json(view(sets[index]))
        case "sticker_set_delete":
            guard let index else { return unavailable }
            guard owned else { return ["error": "This set is not yours.", "code": 403] }
            let name = sets.remove(at: index).set.set
            library.removeAll { $0 == name }; archived.remove(name)
            return ["done": true]
        case "sticker_edit", "sticker_delete":
            guard let (i, j) = stickerIndex() else { return unavailable }
            guard sets[i].owner == demoSelfID else { return ["error": "This set is not yours.", "code": 403] }
            if op == "sticker_delete" {
                guard sets[i].set.stickers.count > 1 else { return ["error": "A set must keep at least one sticker. Delete the whole set instead.", "code": 400] }
                let gone = sets[i].set.stickers.remove(at: j)
                favorites.removeAll { $0 == gone.id }
            } else {
                if let emoji = json["emoji"] as? [String] {
                    guard (1...3).contains(emoji.count) else { return ["error": "A sticker has 1 to 3 emoji.", "code": 400] }
                    sets[i].set.stickers[j].emoji = emoji
                }
                if let position = (json["position"] as? NSNumber)?.intValue {
                    let sticker = sets[i].set.stickers.remove(at: j)
                    sets[i].set.stickers.insert(sticker, at: min(max(0, position), sets[i].set.stickers.count))
                }
            }
            return DemoSpaces.json(view(sets[i]))
        default:
            return ["error": "This is coming in the next version.", "code": 404]
        }
    }
}
