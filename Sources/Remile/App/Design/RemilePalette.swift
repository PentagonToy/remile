import Foundation

enum RemilePalette {
    struct Pair {
        let light: UInt32
        let dark: UInt32

        init(_ light: UInt32, _ dark: UInt32) {
            self.light = light
            self.dark = dark
        }

        func value(dark: Bool) -> UInt32 { dark ? self.dark : light }
        func css(dark: Bool) -> String { String(format: "#%06X", value(dark: dark)) }
    }

    static let printCanvas = Pair(0xF2EEE5, 0x201D1C)
    static let printPaper = Pair(0xF9F6EE, 0x282422)
    static let printField = Pair(0xFFFCF5, 0x1B1817)
    static let printToolbar = Pair(0xEEE8DD, 0x302A27)
    static let printPane = Pair(0xEAE4D9, 0x24201E)
    static let printInk = Pair(0x231F1D, 0xF6EFE3)
    static let printSecondary = Pair(0x615853, 0xCFC2B7)
    static let printAccent = Pair(0x98372B, 0xF39783)
    static let printOnAccent = Pair(0xFFFBF2, 0x291913)

    static let popCanvas = Pair(0xF5F0E7, 0x191B2A)
    static let popHomeCanvas = Pair(0x3953AF, 0x23356D)
    static let popNavigation = Pair(0xFFE7A6, 0x29263A)
    static let popNavigationInk = Pair(0x251D31, 0xFFF3DC)
    static let popToolbar = Pair(0xF4E9D1, 0x29283B)
    static let popPane = Pair(0xE9E8F7, 0x212339)
    static let popField = Pair(0xFFFDF6, 0x1B1E31)
    static let popSurface = Pair(0xFFFAEB, 0x282A41)
    static let popInk = Pair(0x252033, 0xFFF4E4)
    static let popSecondaryInk = Pair(0x554B6A, 0xC4C6DF)
    static let popAccent = Pair(0x423897, 0xB9C9FF)
    static let popOnAccent = Pair(0xFFFFFF, 0x202445)
    static let popGold = Pair(0xFFDB64, 0xFFDB73)
    static let popCyan = Pair(0xB8E5E5, 0x9ACDD1)
    static let popRose = Pair(0xF2C5D8, 0xDFAEC4)
    static let popOnColor = Pair(0x241D2E, 0x241D2E)
    static let popEdge = Pair(0x252033, 0x909ABF)
    static let popShadow = Pair(0x1E1A30, 0x101223)
    static let popHeadline = Pair(0xA32B63, 0xF6A0CB)
    static let popOnCobalt = Pair(0xFFFAE9, 0xFFFAE9)
    static let popCodeCommand = Pair(0x514098, 0xD4C1FF)
    static let popCodeReference = Pair(0x255A72, 0xA8DDF1)
    static let popCodeComment = Pair(0x39614D, 0xA4CBB5)
    static let popCodeExternalEdit = Pair(0x8D376C, 0xF2AACF)
    static let retroNavigation = Pair(0xE9DFD0, 0x283440)
    static let retroToolbar = Pair(0xEEE4D5, 0x25313D)
    static let retroField = Pair(0xF8F1E4, 0x131C25)

    static let canvas = Pair(0xF5F0E7, 0x171F27)
    static let surface = Pair(0xFCF8F0, 0x222E39)
    static let sidebar = Pair(0xE9E0D2, 0x121A21)
    static let header = Pair(0xEDE5D8, 0x1D2730)
    static let ink = Pair(0x283541, 0xF3EADB)
    static let secondaryInk = Pair(0x556473, 0xB5C2CC)
    static let accent = Pair(0x805B24, 0xD6B777)
    static let onAccent = Pair(0xFFF4DC, 0x202C35)
    static let source = Pair(0x293F94, 0xA7C9F0)
    static let success = Pair(0x356A53, 0x87AD99)
    static let warning = Pair(0x94501E, 0xD4945C)
    static let deletion = Pair(0xB03838, 0xE87A75)

    static let storageReference = Pair(0x92600B, 0xFFD66C)
    static let storageMetadata = Pair(0x344C9B, 0x7187C6)
    static let storageApp = Pair(0x9D3F63, 0xE39EB9)

    static let retroPeople = [source, storageApp, success, accent, Pair(0x654589, 0xCDB4EA), Pair(0x00646E, 0x84D4DB)]
    static let popPeople = [popHeadline, popCodeReference, popAccent, popCodeComment, warning, Pair(0x00646E, 0x84D4DB)]
}
