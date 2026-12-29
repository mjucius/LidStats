import AppKit

/// Shows the session ring over the status item. The frames are drawn once and Core Animation plays them,
/// so the animation runs in the window server and doesn't wake LidStats or redraw the stats.
final class ActiveRingView: NSView {
    private struct Key: Equatable {
        var size: NSSize
        var dark: Bool
        var scale: CGFloat
        var animated: Bool
    }

    private static let duration: CFTimeInterval = 10
    private static let framesPerSecond = 8
    private static let animationKey = "ring"
    private let ringLayer = CALayer()
    private var animation: CAKeyframeAnimation?
    private var shown: Key?
    private var sizeConstraints: [NSLayoutConstraint] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(ringLayer)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    // Clicks and hovering belong to the status item underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        withoutImplicitAnimation { ringLayer.frame = bounds }
    }

    private func withoutImplicitAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    func show(on button: NSStatusBarButton, size: NSSize, dark: Bool) {
        if superview !== button {
            removeFromSuperview()
            button.addSubview(self)
            NSLayoutConstraint.activate([centerXAnchor.constraint(equalTo: button.centerXAnchor),
                                         centerYAnchor.constraint(equalTo: button.centerYAnchor)])
        }
        if shown?.size != size {
            NSLayoutConstraint.deactivate(sizeConstraints)
            sizeConstraints = [widthAnchor.constraint(equalToConstant: size.width),
                               heightAnchor.constraint(equalToConstant: size.height)]
            NSLayoutConstraint.activate(sizeConstraints)
        }
        update(size: size, dark: dark)
    }

    func hide() {
        guard superview != nil else { return }
        removeFromSuperview()
        ringLayer.removeAnimation(forKey: Self.animationKey)
        ringLayer.contents = nil
        animation = nil
        shown = nil
    }

    /// Picks up changes to Reduce Motion and to the display's scale while the ring is showing.
    func refresh() {
        guard let shown else { return }
        update(size: shown.size, dark: shown.dark)
    }

    private func update(size: NSSize, dark: Bool) {
        let key = Key(size: size, dark: dark, scale: window?.backingScaleFactor ?? 2,
                      animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if key != shown {
            shown = key
            draw(key)
        }
        // AppKit can drop a layer's animations when it moves the status item to another window.
        if let animation, ringLayer.animation(forKey: Self.animationKey) == nil {
            ringLayer.add(animation, forKey: Self.animationKey)
        }
    }

    private func draw(_ key: Key) {
        let ring = SessionRing(size: key.size, dark: key.dark)
        let count = key.animated ? Int(Self.duration) * Self.framesPerSecond : 1
        let frames = (0..<count).compactMap { ring.image(phase: CGFloat($0) / CGFloat(count), scale: key.scale) }
        ringLayer.removeAnimation(forKey: Self.animationKey)
        animation = nil
        withoutImplicitAnimation {
            ringLayer.contentsScale = key.scale
            ringLayer.contents = frames.first
        }
        guard key.animated, frames.count == count else { return }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames
        animation.calculationMode = .discrete
        animation.duration = Self.duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        let rate = Float(Self.framesPerSecond)
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate * 2, preferred: rate)
        self.animation = animation
    }
}

/// The colored outline shown during a keep-awake session, at one point in its cycle.
private struct SessionRing {
    let size: NSSize
    let dark: Bool
    private let segments: [(path: NSBezierPath, offset: CGFloat)]

    init(size: NSSize, dark: Bool) {
        self.size = size
        self.dark = dark
        let bounds = NSRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
        let outline = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).flattened
        var start = NSPoint.zero
        var last = NSPoint.zero
        var point = NSPoint.zero
        var length: CGFloat = 0
        var paths: [(path: NSBezierPath, distance: CGFloat)] = []
        for index in 0..<outline.elementCount {
            switch outline.element(at: index, associatedPoints: &point) {
            case .moveTo:
                start = point
                last = point
                continue
            case .closePath:
                point = start
            case .lineTo:
                break
            default:
                continue
            }

            let dx = point.x - last.x
            let dy = point.y - last.y
            let distance = hypot(dx, dy)
            if distance > 0 {
                let count = Int(ceil(distance / 2.5))
                for part in 0..<count {
                    let from = CGFloat(part) / CGFloat(count)
                    let to = CGFloat(part + 1) / CGFloat(count)
                    let path = NSBezierPath()
                    path.lineCapStyle = .round
                    path.move(to: NSPoint(x: last.x + dx * from, y: last.y + dy * from))
                    path.line(to: NSPoint(x: last.x + dx * to, y: last.y + dy * to))
                    paths.append((path, length + distance * (from + to) / 2))
                }
                length += distance
            }
            last = point
        }
        segments = paths.map { ($0.path, $0.distance / length) }
    }

    func draw(phase: CGFloat) {
        for (path, offset) in segments {
            let position = offset - phase + (offset < phase ? 1 : 0)
            let highlight = pow((1 + cos((position - 0.16) * 2 * .pi)) / 2, 6)
            let color = NSColor(calibratedHue: position, saturation: dark ? 0.68 : 0.89,
                                brightness: (dark ? 0.86 : 0.58) + 0.14 * highlight, alpha: 1)
            if highlight > 0.05 {
                color.withAlphaComponent(0.22 * highlight).setStroke()
                path.lineWidth = 3
                path.stroke()
            }
            color.setStroke()
            path.lineWidth = 0.9 + 1.2 * highlight
            path.stroke()
        }
    }

    func image(phase: CGFloat, scale: CGFloat) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(phase: phase)
        return context.makeImage()
    }
}
