import AppKit

final class SizeOverlay {
    struct Label: Equatable {
        let text: String
        let right: CGFloat
        let centerY: CGFloat
        let fontSize: CGFloat
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class Canvas: NSView {
        var labels: [Label] = []
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            for label in labels {
                let attributes = SizeOverlay.attributes(fontSize: label.fontSize)
                let size = label.text.size(withAttributes: attributes)
                let bounds = CGRect(x: label.right - size.width, y: label.centerY - size.height / 2,
                                    width: size.width, height: size.height)
                if bounds.intersects(dirtyRect) {
                    label.text.draw(in: bounds, withAttributes: attributes)
                }
            }
        }
    }

    private let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: true)
    private let canvas = Canvas()
    private var relativeWindow = 0

    init() {
        panel.contentView = canvas
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .transient]
        canvas.setAccessibilityElement(false)
    }

    static func label(for row: FinderRow, text: String) -> Label? {
        let fontSize = max(9, min(13, row.frame.height - 7))
        let textWidth = ceil(text.size(withAttributes: attributes(fontSize: fontSize)).width)
        let title = row.favoriteTitle
        let right = title.map { min($0.maxX, row.column.maxX - 20) } ?? (row.column.maxX - 27)
        let left = right - textWidth
        let filenameSize = title.map { ceil($0.height * 0.84) } ?? max(10, min(16, row.frame.height - 5))
        let font = NSFont.systemFont(ofSize: filenameSize, weight: row.isFavorite ? .medium : .regular)
        let nameWidth = row.name.size(withAttributes: [.font: font]).width
        let nameEnd = (title?.minX ?? (row.column.minX + 33)) + nameWidth

        // Keep the text inside the column and leave the disclosure chevron and title clear.
        guard left >= max(nameEnd + 9, row.clip.minX + 3), right <= row.clip.maxX - 2,
              row.frame.midY - fontSize / 2 >= row.clip.minY,
              row.frame.midY + fontSize / 2 <= row.clip.maxY else { return nil }
        return Label(text: text, right: right, centerY: row.frame.midY, fontSize: fontSize)
    }

    func show(labels: [Label], above windowNumber: Int) {
        guard let primary = NSScreen.screens.first, !labels.isEmpty else { hide(); return }
        let bounds = labels.reduce(CGRect.null) { result, label in
            let width = ceil(label.text.size(withAttributes: Self.attributes(fontSize: label.fontSize)).width)
            return result.union(CGRect(x: label.right - width - 2, y: label.centerY - 12,
                                       width: width + 4, height: 24))
        }.integral
        let frame = CGRect(x: bounds.minX, y: primary.frame.maxY - bounds.maxY,
                           width: bounds.width, height: bounds.height)
        let translated = labels.map {
            Label(text: $0.text, right: $0.right - bounds.minX, centerY: $0.centerY - bounds.minY,
                  fontSize: $0.fontSize)
        }

        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if canvas.labels != translated {
            canvas.labels = translated
            canvas.needsDisplay = true
        }
        if relativeWindow != windowNumber || !panel.isVisible {
            relativeWindow = windowNumber
            panel.order(.above, relativeTo: windowNumber)
        }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
        relativeWindow = 0
    }

    private static func attributes(fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular),
         .foregroundColor: NSColor.secondaryLabelColor]
    }
}
