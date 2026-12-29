import SwiftUI
import UIKit

/// What opens inside the «+» sheet, in the photos' place, instead of closing it and coming up as a sheet of its own.
enum AttachPage {
    case file, files, poll, app
}

private struct AttachBackKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }

extension EnvironmentValues {
    /// Set for a screen shown inside the «+» sheet: the way back to the photos, where the same screen in a sheet of its own closes.
    var attachBack: (() -> Void)? {
        get { self[AttachBackKey.self] }
        set { self[AttachBackKey.self] = newValue }
    }
}

/// The leading button of a screen that opens both ways: «Отмена» in a sheet of its own, the back arrow inside the «+» sheet.
struct AttachCancelButton: View {
    let action: () -> Void
    @Environment(\.attachBack) private var back

    var body: some View {
        if back != nil {
            Button(action: action) { Image(systemName: "chevron.backward").fontWeight(.semibold) }.accessibilityLabel(Strings.Common.back)
        } else {
            Button(Strings.Common.cancel, action: action)
        }
    }
}

extension UIColor {
    /// The system's grouped colours, resolved here: iOS 26 makes glass of the named ones in a half-height sheet, and the
    /// chat under it shows through.
    static let attachSheet = UIColor { UIColor.systemGroupedBackground.resolvedColor(with: $0) }
    static let attachTile = UIColor { UIColor.secondarySystemGroupedBackground.resolvedColor(with: $0) }
}
