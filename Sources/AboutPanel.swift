import SwiftUI

/// The standard About panel with a credits block: what the app does, who made it, where to report issues, privacy and licences.
enum AboutPanel {
    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits()])
    }

    static func credits() -> NSAttributedString {
        var lines = [
            String(localized: "Back up your iCloud Photos library to a drive, NAS or folder on your Mac."),
            String(localized: "Made by Amaury Vela · [@amauryvela](https://github.com/AmauryVela)"),
            String(localized: "[Source code and issues](https://github.com/AmauryVela/SpareRoll)"),
            String(localized: "Privacy: your photos and list never leave your Mac, except to the backup location and Immich server you choose."),
        ]
        var libs = String(localized: "[osxphotos](https://github.com/RhetTbull/osxphotos) (MIT)")
        #if !APP_STORE
        libs = String(localized: "[Sparkle](https://sparkle-project.org) (MIT)") + " · " + libs  // the App Store build has no Sparkle
        #endif
        lines.append(String(localized: "Open source: ") + libs)
        if let notices = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md") {
            lines.append("[" + String(localized: "Open-source licenses") + "](" + notices.absoluteString + ")")  // opens in the default app for .md
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 8
        let markdown = lines.joined(separator: "\n")
        guard var text = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: markdown)
        }
        // Label colour follows light/dark; links keep the system link colour because they carry their own attribute.
        text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        text.paragraphStyle = paragraph
        for run in text.runs where run.link == nil { text[run.range].foregroundColor = .labelColor }
        return NSAttributedString(text)
    }
}
