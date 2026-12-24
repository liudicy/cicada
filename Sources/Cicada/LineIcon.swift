import SwiftUI

enum Glyph: String, CaseIterable {
    case activity
    case arrowDown = "arrow-down"
    case arrowDownToLine = "arrow-down-to-line"
    case arrowRight = "arrow-right"
    case arrowUp = "arrow-up"
    case arrowUpRight = "arrow-up-right"
    case audioLines = "audio-lines"
    case bookA = "book-a"
    case captions
    case check
    case chevronDown = "chevron-down"
    case chevronRight = "chevron-right"
    case chevronUp = "chevron-up"
    case chevronsUpDown = "chevrons-up-down"
    case circle
    case circleAlert = "circle-alert"
    case circleCheck = "circle-check"
    case circleDot = "circle-dot"
    case circleX = "circle-x"
    case clipboardPaste = "clipboard-paste"
    case copy
    case ellipsis
    case expand
    case file
    case folder
    case globe
    case hardDrive = "hard-drive"
    case importFile = "import"
    case keyRound = "key-round"
    case languages
    case lock
    case mic
    case micOff = "mic-off"
    case minus
    case monitor
    case network
    case notebookText = "notebook-text"
    case panelRight = "panel-right"
    case panelRightClose = "panel-right-close"
    case panelRightOpen = "panel-right-open"
    case pause
    case pencil
    case play
    case power
    case rotateCcw = "rotate-ccw"
    case rotateCw = "rotate-cw"
    case search
    case settings
    case share
    case stop = "square"
    case trash2 = "trash-2"
    case triangleAlert = "triangle-alert"
    case userRoundCheck = "user-round-check"
    case userRoundPlus = "user-round-plus"
    case usersRound = "users-round"
    case volume2 = "volume-2"
    case close = "x"

    @MainActor private static var cache: [Glyph: NSImage] = [:]

    @MainActor var image: NSImage {
        if let cached = Self.cache[self] { return cached }
        let file = rawValue + ".svg"
        let url = Bundle.main.url(forResource: rawValue, withExtension: "svg", subdirectory: "Lucide")
            ?? URL(fileURLWithPath: "Resources/Lucide").appendingPathComponent(file)
        guard let image = NSImage(contentsOf: url) else {
            assertionFailure("Missing Lucide icon: \(file)")
            return NSImage(size: NSSize(width: 16, height: 16))
        }
        image.isTemplate = true
        Self.cache[self] = image
        return image
    }
}

struct LineIcon: View {
    let glyph: Glyph
    let size: CGFloat

    init(_ glyph: Glyph, size: CGFloat = 16) {
        self.glyph = glyph
        self.size = size
    }

    var body: some View {
        Image(nsImage: glyph.image)
            .renderingMode(.template)
            .resizable()
            .frame(width: size, height: size)
    }
}
