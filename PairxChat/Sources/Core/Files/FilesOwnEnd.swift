import Foundation

/// «Файлы» ended here by this iPhone itself — «Отключить файлы на этом iPhone» or signing out: the server then takes the
/// device as removed, and the extension, still running a moment, may hear `device_removed` and write the mark of a
/// removal (FilesShared.setRemoved). That mark is not a removal by another device: the app neither says «iPhone удалён
/// из «Файлов»» nor erases the files of an earlier install it kept for the person (FilesUnsent). The note stays until
/// «Файлы» are turned on again — the extension's mark may come after the app has finished.
enum FilesOwnEnd {
    static let key = "zeyt.files.ended-here.v1"

    /// Written before anything of the ending is done.
    static func began(_ defaults: UserDefaults) { defaults.set(true, forKey: key) }
    /// «Файлы» on again here: a removal from now on is another device's.
    static func cleared(_ defaults: UserDefaults) { defaults.removeObject(forKey: key) }
    /// Whether a removal mark (`marked`) is another device's removal of this iPhone, to be said and acted on. The note
    /// counts only once the ending has taken this iPhone's keys (`keys` false) or while it runs in this process
    /// (`ending`): an app killed between the note and the keys going keeps «Файлы» on, and a removal by another device
    /// then is one — on a stolen phone, taking it for the person's own ending would keep what must be erased.
    static func isRemoval(marked: Bool, defaults: UserDefaults, keys: Bool = false, ending: Bool = false) -> Bool {
        guard marked else { return false }
        guard defaults.bool(forKey: key) else { return true }
        return keys && !ending
    }
}
