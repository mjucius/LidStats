import AppKit

/// A large, readable stand-in for the status item's tooltip: one metric per row, refreshed while it's open.
/// System tooltips can't change their font size, so this draws its own panel.
final class StatsHover: NSObject {
    private let panel: NSPanel
    private let text = NSTextField(labelWithString: "")
    private weak var button: NSStatusBarButton?
    private var showTimer: Timer?
    private var hovering = false
    /// Whether the panel is open. Its contents only need updating while it is.
    private(set) var isShowing = false
    /// Called as the panel opens, to fill in current readings.
    var willShow: (() -> Void)?
    var enabled = true {
        didSet { if !enabled { hide() } }
    }

    init(button: NSStatusBarButton) {
        self.button = button
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        super.init()
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.layer?.masksToBounds = true
        text.maximumNumberOfLines = 0
        text.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            text.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
            text.topAnchor.constraint(equalTo: background.topAnchor, constant: 9),
            text.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -9)
        ])
        panel.contentView = background
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                              owner: self, userInfo: nil))
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) {
        hovering = true
        guard enabled else { return }
        showTimer?.invalidate()
        // Same short delay as a system tooltip, so passing over the menu bar doesn't flash it.
        showTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            guard let self, self.hovering, self.enabled else { return }
            self.isShowing = true
            self.willShow?()
            self.panel.orderFrontRegardless()
            self.position()
        }
    }

    @objc(mouseExited:) func mouseExited(with event: NSEvent) {
        hovering = false
        hide()
    }

    func hide() {
        showTimer?.invalidate()
        showTimer = nil
        guard isShowing else { return }
        isShowing = false
        panel.orderOut(nil)
    }

    /// Sets the contents; while the panel is open it updates in place.
    func update(title: String, rows: [(label: String, value: String)], note: String? = nil, fontSize: CGFloat) {
        let body = NSFont.systemFont(ofSize: fontSize)
        let bold = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let digits = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        let labelWidth = rows.map { ($0.label as NSString).size(withAttributes: [.font: body]).width }.max() ?? 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: ceil(labelWidth) + fontSize)]
        paragraph.lineSpacing = fontSize * 0.2
        let result = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: NSColor.labelColor
        ])
        if let note {
            result.append(NSAttributedString(string: "\n\(note)", attributes: [.font: bold, .foregroundColor: NSColor.systemOrange]))
        }
        for row in rows {
            result.append(NSAttributedString(string: "\n\(row.label)\t", attributes: [
                .font: body, .foregroundColor: NSColor.secondaryLabelColor
            ]))
            result.append(NSAttributedString(string: row.value, attributes: [.font: digits, .foregroundColor: NSColor.labelColor]))
        }
        result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        guard text.attributedStringValue != result else { return }
        text.attributedStringValue = result
        if panel.isVisible { position() }
    }

    private func position() {
        guard let window = button?.window, let screen = window.screen ?? NSScreen.main else { return }
        let size = panel.contentView?.fittingSize ?? .zero
        let visible = screen.visibleFrame
        var origin = NSPoint(x: window.frame.minX, y: window.frame.minY - size.height - 4)
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}
