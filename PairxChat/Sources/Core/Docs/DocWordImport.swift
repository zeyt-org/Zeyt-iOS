import Foundation

/// «Редактировать в Zeyt»: a Word file read by the core's importer into a new document's first content.
/// The same on the Mac and the iPhone; the platform shows the sheets and makes the copy beside the file
/// (`DocNetDocument.createCopy` → `openCreated(from: seed)` → `placeImported`).
public enum DocWordImport {
    /// What the importer gave: the copy's seed (its first edits are this device's), the pictures to seal and send, and
    /// what changes on the way (the sheet «Часть оформления изменится»).
    public struct Read: Sendable {
        public var seed: DocCopySeed
        public var images: [DocImportedImage]
        /// The file's comments, Word's replies after their thread's first (`placeImported`).
        public var comments: [DocImportedComment]
        /// The sheet's lines, those where text is lost first; empty — no sheet.
        public var lines: [String]
    }

    /// Reads `bytes` (a `.docx`); blocking — not on the main thread. The error is the sheet's one line.
    public static func read(_ bytes: Data) -> Result<Read, ImportError> {
        let peer = docNewPeer()
        do {
            let found = try docDocxImport(bytes: bytes, peer: peer)
            return .success(Read(seed: DocCopySeed(state: found.state, peer: peer), images: found.images, comments: found.comments,
                                 lines: lines(found.simplified)))
        } catch DocModelError.DocxTooLarge {
            return .failure(.tooLarge)
        } catch DocModelError.DocxNotDocx {
            return .failure(.notDocx)
        } catch DocModelError.DocxTimedOut {
            return .failure(.timedOut)
        } catch {
            return .failure(.damaged)
        }
    }

    /// «Автор в файле: {имя}, {дата}»: the file's date without a time and without «г.» — «5 дек. 2025».
    public static func fileAuthorLine(_ name: String, date: Date?) -> String {
        guard let date else { return Strings.DocsImport.fileAuthorNoDate(name) }
        let format = DateFormatter()
        format.locale = AppLanguage.locale
        format.dateFormat = "d MMM y"
        return Strings.DocsImport.fileAuthor(name, format.string(from: date))
    }

    public enum ImportError: Error, Sendable {
        case tooLarge, notDocx, damaged, timedOut
        /// «Не получилось открыть файл как документ» — the reason in one line.
        public var line: String {
            switch self {
            case .tooLarge: return Strings.DocsImport.errorTooLarge
            case .notDocx: return Strings.DocsImport.errorNotDocx
            case .damaged: return Strings.DocsImport.errorDamaged
            case .timedOut: return Strings.DocsImport.errorTimedOut
            }
        }
    }

    /// one line a kind, in the table's order — what is lost first; a kind without a line of
    /// its own yet is «Часть другого оформления станет проще», once, last.
    public static func lines(_ kinds: [DocSimplified]) -> [String] {
        let order: [(DocSimplified, String?)] = [
            (.missingPictures, Strings.DocsImport.simplifiedMissingPictures),
            (.commentDetails, Strings.DocsImport.simplifiedCommentDetails),
            (.trackedChanges, Strings.DocsImport.simplifiedTrackedChanges),
            (.formFields, Strings.DocsImport.simplifiedFormFields),
            (.nestedTables, Strings.DocsImport.simplifiedNestedTables),
            (.tableContent, Strings.DocsImport.simplifiedTableContent),
            (.fields, Strings.DocsImport.simplifiedFields),
            (.shapes, Strings.DocsImport.simplifiedShapes),
            (.footnotes, Strings.DocsImport.simplifiedFootnotes),
            (.headersFooters, Strings.DocsImport.simplifiedHeadersFooters),
            (.pageSetup, Strings.DocsImport.simplifiedPageSetup),
            (.bookmarks, Strings.DocsImport.simplifiedBookmarks),
            (.unsafeLinks, Strings.DocsImport.simplifiedUnsafeLinks),
            (.floatingPictures, Strings.DocsImport.simplifiedFloatingPictures),
            (.lineBreaks, Strings.DocsImport.simplifiedLineBreaks),
            (.textFormatting, Strings.DocsImport.simplifiedTextFormatting),
            (.paragraphFormatting, Strings.DocsImport.simplifiedParagraphFormatting),
            (.listFormatting, Strings.DocsImport.simplifiedListFormatting),
            (.tableFormatting, Strings.DocsImport.simplifiedTableFormatting),
            (.taskLists, Strings.DocsImport.simplifiedTaskLists),
        ]
        var out = order.filter { kinds.contains($0.0) }.compactMap(\.1)
        let known = Set(order.compactMap { $0.1 == nil ? nil : $0.0 })
        if kinds.contains(where: { !known.contains($0) }) { out.append(Strings.DocsImport.simplifiedOther) }
        return out
    }
}
