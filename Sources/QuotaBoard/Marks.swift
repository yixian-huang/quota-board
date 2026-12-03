import AppKit

enum Mark {
    enum Kind: Equatable {
        case board
        case claude
        case codex
        case cursor
        case grok
        case antigravity
    }

    static func kind(for snapshot: ProviderSnapshot) -> Kind? {
        let id = snapshot.id.lowercased()
        if id == "claude" || id.hasPrefix("claude-") { return .claude }
        if id == "cursor" || id.hasPrefix("cursor-") { return .cursor }
        if id == "grok" || id.hasPrefix("grok-") { return .grok }
        if id == "codex" || id.hasPrefix("codex-") { return .codex }
        if id == "antigravity" || id.hasPrefix("antigravity-") { return .antigravity }
        return nil
    }

    /// Board is drawn. The platforms are the icons shipped on their own sites.
    static func icon(_ kind: Kind, side: CGFloat, appearance: NSAppearance? = nil) -> NSImage {
        if kind == .board {
            return boardIcon(side: side)
        }
        guard let source = official(kind, appearance: appearance) else {
            return boardIcon(side: side)
        }
        let image = (source.copy() as? NSImage) ?? source
        image.size = NSSize(width: side, height: side)
        image.isTemplate = false
        return image
    }

    private static func official(_ kind: Kind, appearance: NSAppearance?) -> NSImage? {
        switch kind {
        case .board:
            return nil
        case .claude:
            return bundled("claude")
        case .codex:
            return bundled("codex")
        case .cursor:
            let dark = appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return bundled(dark ? "cursor-dark" : "cursor") ?? bundled("cursor")
        case .grok:
            return bundled("grok")
        case .antigravity:
            return bundled("antigravity")
        }
    }

    private nonisolated(unsafe) static var bundledImages: [String: NSImage] = [:]
    private static let bundledLock = NSLock()

    private static func bundled(_ name: String) -> NSImage? {
        if let cached = bundledLock.withLock({ bundledImages[name] }) {
            return cached
        }
        guard let url = ResourceBundle.shared?.url(forResource: name, withExtension: "png") else { return nil }
        guard let image = NSImage(contentsOf: url) else { return nil }
        return bundledLock.withLock {
            if let cached = bundledImages[name] { return cached }
            bundledImages[name] = image
            return image
        }
    }

    private static func boardIcon(side: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            boardTile(in: rect)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Deep green tile with three quota bars. Only the panel header uses this.
    private static func boardTile(in rect: NSRect) {
        let tile = rect.insetBy(dx: rect.width * 0.04, dy: rect.height * 0.04)
        let plate = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.24, yRadius: tile.width * 0.24)
        NSColor(srgbRed: 0.11, green: 0.46, blue: 0.32, alpha: 1).setFill()
        plate.fill()
        NSColor.white.setStroke()
        plate.lineWidth = max(1, rect.width * 0.06)
        plate.stroke()
        let glyph = tile.insetBy(dx: tile.width * 0.2, dy: tile.height * 0.2)
        NSColor.white.setFill()
        let gap = glyph.height * 0.16
        let barHeight = (glyph.height - gap * 2) / 3
        let fractions: [CGFloat] = [1, 0.62, 0.3]
        for (index, fraction) in fractions.enumerated() {
            let y = glyph.minY + CGFloat(index) * (barHeight + gap)
            NSBezierPath(
                roundedRect: NSRect(x: glyph.minX, y: y, width: max(barHeight, glyph.width * fraction), height: barHeight),
                xRadius: barHeight / 2,
                yRadius: barHeight / 2
            ).fill()
        }
    }
}

enum MenuBarTitle {
    struct Face: Equatable {
        var title: String
        var kind: Mark.Kind?
    }

    /// Plain title plus optional mark. Status items render `image` + `title`
    /// more reliably than an attributed string with an attachment.
    static func face(
        _ snapshots: [ProviderSnapshot],
        now: Date = .now
    ) -> Face {
        guard let item = MenuTitle.item(for: snapshots, now: now) else {
            let fallback = snapshots.contains { $0.error != nil } ? "额度不可用" : "读取中"
            return Face(title: fallback, kind: .board)
        }
        return Face(title: "\(item.percent)%", kind: item.kind)
    }

    static func attributed(
        _ snapshots: [ProviderSnapshot],
        now: Date = .now,
        appearance: NSAppearance? = nil
    ) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let text: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
        ]
        let face = face(snapshots, now: now)
        let title = NSMutableAttributedString()
        if let kind = face.kind {
            title.append(piece(Mark.icon(kind, side: 14, appearance: appearance), font: font))
            title.append(NSAttributedString(string: " ", attributes: text))
        }
        title.append(NSAttributedString(string: face.title, attributes: text))
        return title
    }

    private static func piece(_ image: NSImage, font: NSFont) -> NSAttributedString {
        let side: CGFloat = 14
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
        return NSAttributedString(attachment: attachment)
    }
}

/// The SwiftPM resource bundle, looked up without `Bundle.module`, which stops the
/// program when the bundle is not where that SwiftPM version expects it.
enum ResourceBundle {
    static let name = "QuotaBoard_QuotaBoard.bundle"

    private final class Finder {}

    /// In an app: Contents/Resources. Beside a bare binary: its own folder.
    /// Under `swift test`: beside the test bundle that holds this code.
    static let shared: Bundle? = {
        let code = Bundle(for: Finder.self)
        return locate(in: [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle.main.executableURL?.deletingLastPathComponent(),
            code.resourceURL,
            code.bundleURL.deletingLastPathComponent(),
        ])
    }()

    static func locate(in folders: [URL?]) -> Bundle? {
        for folder in folders.compactMap({ $0 }) {
            if let bundle = Bundle(url: folder.appendingPathComponent(name)) { return bundle }
        }
        return nil
    }
}
