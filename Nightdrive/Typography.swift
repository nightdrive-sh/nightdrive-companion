import SwiftUI

/// The shell's type, the page's and Nightdrive's (#4164): Inter for the UI, JetBrains Mono for what is typed as is (an
/// address, a command). The files are in `Fonts/` with their licences, listed in Info.plist's UIAppFonts. Static
/// files, one per weight, rather than Inter's variable one: a custom font's weight is picked by its name, which works
/// on every iOS, where `.weight()` on a variable custom font isn't sure to move its axis.
/// Sizes are Tasks' roles (quickshell/Theme.qml's size), the page's too, scaled with Dynamic Type from the text style.
extension Font {
    static func inter(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(interName(weight), size: size, relativeTo: style)
    }

    static func mono(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("JetBrainsMono-Regular", size: size, relativeTo: style)
    }

    /// The PostScript name of Inter's file nearest the weight
    private static func interName(_ weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: "Inter-Bold"
        case .semibold: "Inter-SemiBold"
        case .medium: "Inter-Medium"
        default: "Inter-Regular"
        }
    }
}

/// Text sizes by role, Tasks' (Theme.qml size): the few the shell's screens use
enum TypeSize {
    static let small: CGFloat = 12      // small print under the rest
    static let body: CGFloat = 13       // an error line, a command in a sentence
    static let text: CGFloat = 15       // the main text, a field, a button, the banner (a touch screen's: Tasks' lead)
    static let display: CGFloat = 20    // a dialog's heading (Can't reach)
    static let title: CGFloat = 26      // a page's heading (Setup's Nightdrive)
}
