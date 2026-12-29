import UIKit

/// Chat-scoped palette. The host supplies its resolved Pairx theme, including
/// explicit light/dark preference rather than relying on the device appearance.
///
/// Monochrome: a design language like X's instead of Telegram's blue — true black on the dark theme,
/// white on the light one, near-neutral greys, and no coloured accent: the accent is the text colour itself, and main
/// buttons are the text colour filled with the background's colour on them. Colour is left to people (avatars, names)
/// and to meaning (red for destructive actions, green for success). Replaced «Сланец».
struct PairxChatPalette {
    let background: UIColor
    let surface: UIColor
    let secondary: UIColor
    let text: UIColor
    let muted: UIColor
    let line: UIColor
    let accent: UIColor
    let accentSoft: UIColor
    let good: UIColor

    static func resolved(dark: Bool) -> PairxChatPalette {
        if dark {
            return PairxChatPalette(
                background: hex(0x000000), surface: hex(0x111316), secondary: hex(0x1c1f24),
                text: hex(0xf1f3f5), muted: hex(0x7e858f), line: hex(0x25292f),
                accent: hex(0xf1f3f5), accentSoft: hex(0x1c1f24), good: hex(0x71d9b4)
            )
        }
        return PairxChatPalette(
            background: hex(0xffffff), surface: hex(0xf4f5f7), secondary: hex(0xeaecef),
            text: hex(0x0f1114), muted: hex(0x687079), line: hex(0xe5e7eb),
            accent: hex(0x0f1114), accentSoft: hex(0xeaecef), good: hex(0x238b6a)
        )
    }

    static let scannerButtonFill = hex(0x226cf0)

    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
