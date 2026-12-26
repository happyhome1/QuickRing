import AppKit
import WebKit

extension NSScreen {
    static var current: NSScreen? {
        screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main ?? screens.first
    }
}

final class RingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    let web: WKWebView
    private let maskContainer = NSView()
    private let maskShape = CAShapeLayer()
    private let designSize = NSSize(width: 1040, height: 550)
    private var zoom: CGFloat = 1
    var onQuit: (() -> Void)?
    var onFold: (() -> Void)?
    var onSettings: (() -> Void)?

    init(configuration: WKWebViewConfiguration) {
        web = WKWebView(frame: NSRect(origin: .zero, size: designSize), configuration: configuration)
        super.init(
            contentRect: NSRect(origin: .zero, size: designSize), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        title = "QuickRing 光圈"
        level = .floating
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        isMovable = false
        acceptsMouseMovedEvents = true
        let parent = NSView(frame: NSRect(origin: .zero, size: designSize))
        parent.wantsLayer = true
        contentView = parent
        maskContainer.wantsLayer = true
        maskContainer.layer?.mask = maskShape
        maskContainer.frame = parent.bounds
        maskContainer.autoresizingMask = [.width, .height]
        parent.addSubview(maskContainer)
        web.wantsLayer = true
        web.underPageBackgroundColor = .clear
        web.allowsBackForwardNavigationGestures = false
        web.allowsLinkPreview = false
        web.allowsMagnification = false
        web.autoresizingMask = [.width, .height]
        maskContainer.addSubview(web)
        updateMask()
    }
    /// Mask public layers instead of setting private WKWebView transparency flags.
    /// Layout is always 1040 x 550 CSS points, scaled uniformly for small screens.
    private func updateMask() {
        func scaled(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: x * zoom, y: y * zoom, width: w * zoom, height: h * zoom)
        }
        let path = CGMutablePath()
        path.addRoundedRect(in: scaled(35, 31, 500, 488), cornerWidth: 29 * zoom, cornerHeight: 29 * zoom)
        path.addEllipse(in: scaled(567, 56, 438, 438))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskShape.frame = maskContainer.bounds
        maskShape.path = path
        if let layer = contentView?.layer {
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: -5 * zoom)
            layer.shadowOpacity = 0.19
            layer.shadowRadius = 12 * zoom
            layer.shadowPath = path
        }
        CATransaction.commit()
    }
    func align(to screen: NSScreen?) {
        guard let visible = screen?.visibleFrame else { return }
        let scale = min(1, visible.width / designSize.width, visible.height / designSize.height)
        let size = NSSize(width: designSize.width * scale, height: designSize.height * scale)
        let position = NSPoint(
            x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded())
        zoom = scale
        setFrame(NSRect(origin: position, size: size), display: false)
        web.pageZoom = scale
        updateMask()
    }
    func present(on screen: NSScreen?) {
        if !isVisible { align(to: screen) }
        orderFrontRegardless()
        makeKey()
        makeFirstResponder(web)
    }
    func snapshotOrb(_ completion: @escaping (NSImage?) -> Void) {
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 700 * zoom, y: 189 * zoom, width: 172 * zoom, height: 172 * zoom)
        config.snapshotWidth = 112
        config.afterScreenUpdates = false
        web.takeSnapshot(with: config) { image, _ in completion(image) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command || flags == [.command, .shift] else {
            return super.performKeyEquivalent(with: event)
        }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch key {
        case "q":
            onQuit?()
            return true
        case "w":
            onFold?()
            return true
        case ",":
            onSettings?()
            return true
        default: break
        }
        let actions = [
            "x": "cut:", "v": "paste:", "c": "copy:", "a": "selectAll:",
            "z": flags.contains(.shift) ? "redo:" : "undo:",
        ]
        if let action = actions[key], tryToPerformInWeb(NSSelectorFromString(action)) { return true }
        return super.performKeyEquivalent(with: event)
    }
    private func tryToPerformInWeb(_ action: Selector) -> Bool {
        var next: NSResponder? = firstResponder
        while let responder = next, responder !== self {
            if responder.responds(to: action) { return NSApp.sendAction(action, to: responder, from: self) }
            next = responder.nextResponder
        }
        return false
    }
}

final class OrbPanel: NSPanel {
    let orb = OrbView(frame: NSRect(x: 0, y: 0, width: 78, height: 72))
    init() {
        super.init(
            contentRect: orb.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        hasShadow = false
        isOpaque = false
        level = .floating
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = orb
        animationBehavior = .none
        title = "光圈悬浮球"
        let defaults = UserDefaults.standard
        if let old = defaults.string(forKey: "orb.origin") {
            setFrameOrigin(NSPointFromString(old))
        } else if let bounds = NSScreen.current?.visibleFrame {
            setFrameOrigin(NSPoint(x: bounds.maxX - frame.width - 15, y: bounds.midY - frame.height / 2))
        }
        stayVisible()
    }
    override var canBecomeKey: Bool { false }
    func stayVisible() {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        guard
            let bounds = (NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.current)?
                .visibleFrame
        else { return }
        let x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
        let y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
        setFrameOrigin(NSPoint(x: x, y: y))
    }
}
final class OrbView: NSView {
    var activate: (() -> Void)?
    var menuRequest: (() -> Void)?
    var snapshot: NSImage? { didSet { needsDisplay = true } }
    private var pending = 0, urgent = 0
    private var click: NSPoint?, origin: NSPoint?
    private var dragged = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func setCounts(pending: Int, urgent: Int) {
        self.pending = pending
        self.urgent = urgent
        let text = "光圈 · 未完成 \(pending) 项，紧急 \(urgent) 项"
        toolTip = text
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
        needsDisplay = true
    }
    override func accessibilityPerformPress() -> Bool {
        activate?()
        return true
    }
    override func mouseDown(with event: NSEvent) {
        click = NSEvent.mouseLocation
        origin = window?.frame.origin
        dragged = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let click, let origin else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - click.x
        let dy = current.y - click.y
        if !dragged && hypot(dx, dy) < 3 { return }
        dragged = true
        window?.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
    }
    override func mouseUp(with event: NSEvent) {
        defer {
            click = nil
            origin = nil
        }
        if dragged, let panel = window as? OrbPanel {
            panel.stayVisible()
            UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "orb.origin")
        } else if click != nil {
            activate?()
        }
    }
    override func rightMouseDown(with event: NSEvent) { menuRequest?() }
    override func draw(_ dirtyRect: NSRect) {
        let ring = NSRect(x: 8, y: 9, width: 54, height: 54)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: ring).fill()
        NSGraphicsContext.restoreGraphicsState()
        if let snapshot {
            NSGraphicsContext.saveGraphicsState()
            let imageRect = ring.insetBy(dx: 1, dy: 1)
            NSBezierPath(ovalIn: imageRect).addClip()
            snapshot.draw(in: imageRect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            Emblem.draw(in: ring, round: true)
        }
        if pending > 0 { badge(min(pending, 100) > 99 ? "99+" : String(pending), y: 47, color: .systemBlue) }
        if urgent > 0 { badge(urgent > 9 ? "!9+" : "!\(urgent)", y: 6, color: .systemRed) }
    }
    private func badge(_ text: String, y: CGFloat, color: NSColor) {
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: style)
        let rect = NSRect(x: 46, y: y, width: max(19, size.width + 8), height: 19)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9.5, yRadius: 9.5)
        color.setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.95).setStroke()
        path.lineWidth = 1.25
        path.stroke()
        (text as NSString).draw(
            at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: style)
    }
}
