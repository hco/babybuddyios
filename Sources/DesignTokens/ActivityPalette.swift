/// The activity colours as hex values, light and dark. ``BBColor`` builds the app's and the
/// widgets' colours from these, and the Apple Watch, which can't compile `Sources/Shared`, reads
/// the dark ones, so a feeding is the same green everywhere. Plain strings: no UIKit, no SwiftUI.
enum ActivityPalette {
    struct Pair {
        let light: String
        let dark: String
    }

    static let brand = Pair(light: "37ABE9", dark: "37ABE9")
    static let danger = Pair(light: "A72431", dark: "E0727D")
    static let feeding = Pair(light: "239556", dark: "6CC191")
    static let sleep = Pair(light: "4A5DB0", dark: "9AA8E0")
    static let tummy = Pair(light: "FF8F00", dark: "E3A55C")
    static let pumping = Pair(light: "44C4DD", dark: "5FC6DA")
    static let change = Pair(light: "8A6D3B", dark: "C9AF83")
    static let note = Pair(light: "6C757D", dark: "9AA0A6")
}
